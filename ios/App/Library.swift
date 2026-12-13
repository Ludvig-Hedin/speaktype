import Foundation

/// Everything Hum has written down on this iPhone: dictations, meetings and files.
/// The list is one JSON file; each meeting or file has its own folder for its audio.
@MainActor
final class Library: ObservableObject {
    static let shared = Library(root: Library.defaultRoot)

    /// Newest first.
    @Published private(set) var items: [HistoryItem] = []
    /// Deleted meetings and when, so sync can delete them on the Mac too.
    @Published private(set) var tombstones: [String: Date] = [:]

    let root: URL
    /// Items that were being written down when Hum last quit. The app resumes them.
    private(set) var interrupted: [UUID] = []
    private let saveQueue = DispatchQueue(label: "com.ludvighedin.hum.library")

    static let maxDictations = 2000

    static var defaultRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        // Screenshot runs use their own folder and never see real recordings.
        if ProcessInfo.processInfo.arguments.contains("-uiSnapshots") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("HumSnapshots", isDirectory: true)
        }
        #endif
        return support.appendingPathComponent("Hum", isDirectory: true)
    }

    private struct Saved: Codable {
        var items: [HistoryItem]
        var tombstones: [String: Date]?
    }

    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder.hum.decode(Saved.self, from: data) else { return }
        items = saved.items.map { item in
            var item = item
            // Hum was closed mid-recording: keep what reached the disk and write it down.
            if item.isRecording == true {
                item.isRecording = nil
                interrupted.append(item.id)
            }
            if item.isProcessing == true {
                item.isProcessing = false
                interrupted.append(item.id)
            }
            return item
        }
        tombstones = saved.tombstones ?? [:]
    }

    private var fileURL: URL { root.appendingPathComponent("library.json") }

    var dictations: [HistoryItem] { items.filter { $0.kind == .dictation } }
    /// Meetings and files, without one that is being recorded right now.
    var meetings: [HistoryItem] { items.filter { $0.isMeetingLike && $0.isRecording != true } }

    func item(_ id: UUID) -> HistoryItem? { items.first { $0.id == id } }

    /// The interrupted items, once: a later failure is not retried by itself again.
    func takeInterrupted() -> [UUID] {
        defer { interrupted = [] }
        return interrupted
    }

    // MARK: - Changes

    func add(_ item: HistoryItem) {
        items.insert(item, at: 0)
        items.sort { $0.date > $1.date }
        trimDictations()
        save()
    }

    /// Changes one item and marks it updated now, so sync sends it.
    func update(_ id: UUID, touch: Bool = true, _ change: (inout HistoryItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        change(&item)
        if touch { item.updatedAt = Date() }
        guard item != items[index] else { return }
        items[index] = item
        save()
    }

    func delete(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        if item.isMeetingLike { tombstones[id.uuidString] = Date() }
        // The audio goes only once the list without this item is safely on disk.
        save(thenRemove: folderURL(id))
    }

    /// Drops a recording that was discarded or too short. Never synced, so no deletion mark.
    func discardRecording(_ id: UUID) {
        items.removeAll { $0.id == id }
        save(thenRemove: folderURL(id))
    }

    /// After signing out: removes what other devices sent and the deletion marks, so none of
    /// it reaches another account. What was recorded on this iPhone stays.
    func forgetSynced() {
        items.removeAll { $0.fromSync == true }
        tombstones = [:]
        save()
    }

    func deleteAllDictations() {
        items.removeAll { $0.kind == .dictation }
        save()
    }

    /// Saves a meeting that came from another device (no audio), or applies its deletion.
    func applySynced(_ note: MeetingNote) {
        guard let id = UUID(uuidString: note.clientId) else { return }
        let updated = Date(timeIntervalSince1970: note.updatedAt / 1000)
        if note.deleted {
            let existed = items.contains { $0.id == id }
            items.removeAll { $0.id == id }
            tombstones[note.clientId] = updated
            save(thenRemove: existed ? folderURL(id) : nil)
            return
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            var item = items[index]
            item.title = note.title
            item.transcript = note.transcript
            item.summary = note.summary
            item.notes = note.notes
            item.folder = note.folder
            item.duration = note.durationSeconds
            if !note.transcript.isEmpty { item.failureReason = nil }
            item.updatedAt = updated
            items[index] = item
        } else {
            var item = HistoryItem(id: id, date: Date(timeIntervalSince1970: note.createdAt / 1000), kind: .meeting,
                                   transcript: note.transcript, duration: note.durationSeconds, title: note.title)
            item.summary = note.summary
            item.notes = note.notes
            item.folder = note.folder
            item.fromSync = true
            item.updatedAt = updated
            items.append(item)
            items.sort { $0.date > $1.date }
        }
        tombstones.removeValue(forKey: note.clientId)
        save()
    }

    func addSyncedDictations(_ notes: [HistoryNote]) {
        let known = Set(items.map { $0.id.uuidString })
        var added = false
        for note in notes where !known.contains(note.clientId) {
            guard let id = UUID(uuidString: note.clientId) else { continue }
            var item = HistoryItem(id: id, date: Date(timeIntervalSince1970: note.createdAt / 1000), kind: .dictation,
                                   transcript: note.text)
            item.fromSync = true
            items.append(item)
            added = true
        }
        guard added else { return }
        items.sort { $0.date > $1.date }
        // Downloads never push out a dictation made here: it may not be uploaded yet.
        trimDictations(evictLocal: false)
        save()
    }

    /// Keeps at most `maxDictations`, dropping the oldest from other devices first.
    private func trimDictations(evictLocal: Bool = true) {
        var excess = dictations.count - Self.maxDictations
        guard excess > 0 else { return }
        var drop = Set<UUID>()
        for item in items.reversed() where excess > 0 && item.kind == .dictation && item.fromSync == true {
            drop.insert(item.id)
            excess -= 1
        }
        if evictLocal {
            for item in items.reversed() where excess > 0 && item.kind == .dictation && !drop.contains(item.id) {
                drop.insert(item.id)
                excess -= 1
            }
        }
        items.removeAll { drop.contains($0.id) }
    }

    // MARK: - Files

    func folderURL(_ id: UUID) -> URL {
        root.appendingPathComponent("Items", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func audioURL(_ item: HistoryItem) -> URL? {
        guard let name = item.audioFileName else { return nil }
        let url = folderURL(item.id).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// True when the last write failed (full disk). The next change tries again.
    @Published private(set) var saveFailed = false

    /// Writes the list off the main thread, in order, atomically. `folder` (an item's audio)
    /// is removed only after the write succeeded, so a failed write never strands an item
    /// without its audio.
    private func save(thenRemove folder: URL? = nil) {
        let saved = Saved(items: items, tombstones: tombstones)
        let url = fileURL
        saveQueue.async { [weak self] in
            var ok = false
            if let data = try? JSONEncoder.hum.encode(saved) {
                ok = (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
            }
            if ok, let folder { try? FileManager.default.removeItem(at: folder) }
            Task { @MainActor in
                if self?.saveFailed != !ok { self?.saveFailed = !ok }
            }
        }
    }

    /// Waits until every queued save is on disk (tests and screenshots).
    func flush() { saveQueue.sync {} }

    #if DEBUG
    func replaceForSnapshots(_ items: [HistoryItem]) {
        self.items = items.sorted { $0.date > $1.date }
    }
    #endif
}

extension JSONEncoder {
    static var hum: JSONEncoder {
        // Dates as plain numbers keep sub-second precision, which sync compares.
        JSONEncoder()
    }
}

extension JSONDecoder {
    static var hum: JSONDecoder {
        JSONDecoder()
    }
}
