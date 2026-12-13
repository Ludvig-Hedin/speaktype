import Combine
import Foundation

/// Keeps the iPhone and the Mac in step through the Hum account: language, polish and the
/// personal dictionary always; dictations and meeting notes only when "Sync history" is on.
/// Text only, never audio.
@MainActor
final class HumSync: ObservableObject {
    static let shared = HumSync()

    enum Status: Equatable { case idle, syncing, synced(Date), failed(String) }

    @Published private(set) var status: Status = .idle
    /// The account's history switch (shared by every device).
    @Published private(set) var historyEnabled = false

    private let defaults: UserDefaults
    private var scheduled: Task<Void, Never>?
    private var running = false
    private var again = false
    private var revision: String?
    private var cancellables: Set<AnyCancellable> = []
    /// Changes when the account changes, so answers for the old account are thrown away.
    private var generation = 0

    private enum Key {
        static let known = "humSyncKnown"
        static let uploaded = "humSyncUploadedHistory"
        static let historyEnabled = "humSyncHistoryEnabled"
    }

    init(defaults: UserDefaults = AppSettings.store) {
        self.defaults = defaults
        historyEnabled = defaults.bool(forKey: Key.historyEnabled)
    }

    /// Hooks settings and meeting changes up to a quiet, delayed sync.
    func start() {
        AppSettings.shared.onSyncedChange = { [weak self] in self?.schedule(after: 2) }
        Library.shared.$items
            .map { items in items.filter(\.isMeetingLike).map(\.updatedAt) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.schedule(after: 8) }
            .store(in: &cancellables)
        schedule(after: 0)
    }

    func accountChanged() {
        generation += 1
        scheduled?.cancel()
        revision = nil
        if !HumAccount.shared.isSignedIn {
            // Dictionary words that came from the account leave with it.
            if let known {
                let accountWords = Set(known.dictionary.filter { !$0.value.deleted }.keys.map { $0.lowercased() })
                let settings = AppSettings.shared
                let kept = settings.dictionary.split(whereSeparator: \.isNewline)
                    .filter { !accountWords.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
                    .joined(separator: "\n")
                if kept != settings.dictionary { settings.applyRemote { $0.dictionary = kept } }
            }
            defaults.removeObject(forKey: Key.known)
            defaults.removeObject(forKey: Key.uploaded)
            historyEnabled = false
            defaults.set(false, forKey: Key.historyEnabled)
            status = .idle
            // What came from that account stays with it, so a different account signing in
            // next never receives it.
            Library.shared.forgetSynced()
            return
        }
        schedule(after: 0)
    }

    func dictationAdded() {
        if historyEnabled { schedule(after: 10) }
    }

    func schedule(after seconds: Double) {
        guard HumAccount.shared.isSignedIn else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard HumAccount.shared.isSignedIn else { return }
        guard !running else {
            again = true
            return
        }
        running = true
        status = .syncing
        defer { running = false }
        repeat {
            again = false
            do {
                try await settingsRound()
                if historyEnabled {
                    try await historyRound()
                    try await meetingsRound()
                }
                status = .synced(Date())
            } catch {
                status = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't sync. Hum tries again later.")
                // A sign-in during the failed round asked for another one.
                if !again || !HumAccount.shared.isSignedIn { return }
            }
        } while again
    }

    // MARK: - Settings and dictionary

    private func currentValues() -> [String: SyncValue] {
        let settings = AppSettings.shared
        return ["spokenLanguage": .string(settings.language), "polishEnabled": .bool(settings.polish),
                "removeFillerWords": .bool(settings.removeFillers)]
    }

    private var known: SyncDocument? {
        get { defaults.data(forKey: Key.known).flatMap { try? JSONDecoder().decode(SyncDocument.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.known) }
    }

    private func settingsRound() async throws {
        let first = known == nil
        // The first time, this iPhone's defaults must not beat what the account already has.
        let now = first ? 1 : (Date().timeIntervalSince1970 * 1000).rounded()
        let valuesAtStart = currentValues()
        let dictionaryAtStart = AppSettings.shared.dictionary
        let local = SettingsSync.stamp(known: known ?? SyncDocument(), values: valuesAtStart,
                                       dictionaryText: dictionaryAtStart, now: now)
        let (data, status, headers) = try await request("GET", "/v1/sync")
        guard (200...299).contains(status), var remote = try? JSONDecoder().decode(SyncDocument.self, from: data) else {
            throw SyncError.server
        }
        revision = headers["x-hum-history-revision"] ?? revision
        let outgoing = SettingsSync.outgoing(local: local, remote: remote)
        if !outgoing.settings.isEmpty || !outgoing.dictionary.isEmpty {
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(outgoing))
            var trimmed = body as? [String: Any] ?? [:]
            trimmed.removeValue(forKey: "historyEnabled")
            trimmed.removeValue(forKey: "historyEnabledUpdatedAt")
            let (merged, putStatus, _) = try await request("PUT", "/v1/sync", body: trimmed)
            guard (200...299).contains(putStatus), let result = try? JSONDecoder().decode(SyncDocument.self, from: merged) else {
                throw SyncError.server
            }
            remote = result
        }
        let merged = SettingsSync.merge(local: local, remote: remote)
        // Changed on this iPhone while the answer was on its way: keep that change and send it
        // in another round instead of putting the older values back.
        guard currentValues() == valuesAtStart, AppSettings.shared.dictionary == dictionaryAtStart else {
            again = true
            return
        }
        apply(merged)
        known = merged
        setHistory(merged.historyEnabled ?? false)
    }

    private func apply(_ merged: SyncDocument) {
        let settings = AppSettings.shared
        let text = SettingsSync.dictionaryText(current: settings.dictionary, merged: merged)
        settings.applyRemote { settings in
            if case .string(let language)? = merged.settings["spokenLanguage"]?.value, settings.language != language {
                settings.language = language
            }
            if case .bool(let polish)? = merged.settings["polishEnabled"]?.value, settings.polish != polish {
                settings.polish = polish
            }
            if case .bool(let fillers)? = merged.settings["removeFillerWords"]?.value, settings.removeFillers != fillers {
                settings.removeFillers = fillers
            }
            if settings.dictionary != text { settings.dictionary = text }
        }
    }

    private func setHistory(_ enabled: Bool) {
        historyEnabled = enabled
        defaults.set(enabled, forKey: Key.historyEnabled)
    }

    /// Turns history sync on or off for the whole account (every device).
    func setHistoryEnabled(_ enabled: Bool) async {
        guard HumAccount.shared.isSignedIn else { return }
        let previous = historyEnabled
        setHistory(enabled)
        do {
            var headers: [String: String] = [:]
            if let revision { headers["X-Hum-History-Revision"] = revision }
            let now = (Date().timeIntervalSince1970 * 1000).rounded()
            let (_, status, _) = try await request("PUT", "/v1/sync",
                                                   body: ["historyEnabled": enabled, "historyEnabledUpdatedAt": now],
                                                   headers: headers)
            if status == 409 {
                setHistory(previous)
                self.status = .failed("History was just changed on another device. Try again.")
                await syncNow()
                return
            }
            guard (200...299).contains(status) else { throw SyncError.server }
            if enabled { await syncNow() }
        } catch {
            setHistory(previous)
            status = .failed("Couldn't change history sync. Try again.")
        }
    }

    // MARK: - Dictation history

    private var uploaded: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.uploaded) ?? []) }
        set { defaults.set(Array(newValue), forKey: Key.uploaded) }
    }

    private func historyRound() async throws {
        var remoteIDs = Set<String>()
        var incoming: [HistoryNote] = []
        var cursor: String?
        var pages = 0
        repeat {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let (data, status, _) = try await request("GET", "/v1/sync/history", query: query)
            if status == 403 { setHistory(false); return }
            guard (200...299).contains(status), let page = try? JSONDecoder().decode(HistoryPage.self, from: data) else {
                throw SyncError.server
            }
            incoming += page.items
            remoteIDs.formUnion(page.items.map(\.clientId))
            cursor = page.cursor
            pages += 1
        } while cursor != nil && pages < 40
        Library.shared.addSyncedDictations(incoming)

        let local = Library.shared.dictations.filter { $0.fromSync != true && !$0.transcript.isEmpty }.map {
            HistoryNote(clientId: $0.id.uuidString, text: $0.transcript,
                        createdAt: ($0.date.timeIntervalSince1970 * 1000).rounded(), appName: "iPhone", wordCount: $0.wordCount)
        }
        var done = uploaded.union(remoteIDs)
        let pending = SyncMerge.historyToPush(local: local, remoteIDs: done)
        for batch in stride(from: 0, to: pending.count, by: 50).map({ Array(pending[$0..<min($0 + 50, pending.count)]) }) {
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["items": batch]))
            let (_, status, _) = try await request("POST", "/v1/sync/history", body: body)
            if status == 403 { setHistory(false); return }
            guard (200...299).contains(status) else { throw SyncError.server }
            done.formUnion(batch.map(\.clientId))
            uploaded = done
        }
    }

    private struct HistoryPage: Decodable {
        var items: [HistoryNote]
        var cursor: String?
    }

    // MARK: - Meeting notes

    private struct MeetingPage: Decodable {
        var items: [MeetingNote]
        var cursor: String?
    }

    private func meetingsRound() async throws {
        var remote: [MeetingNote] = []
        var cursor: String?
        var pages = 0
        repeat {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let (data, status, _) = try await request("GET", "/v1/sync/meetings", query: query)
            if status == 404 { return }  // An older backend without meeting sync.
            if status == 403 { setHistory(false); return }
            guard (200...299).contains(status), let page = try? JSONDecoder().decode(MeetingPage.self, from: data) else {
                throw SyncError.server
            }
            remote += page.items
            cursor = page.cursor
            pages += 1
        } while cursor != nil && pages < 40

        let library = Library.shared
        // Only finished meetings travel; one still being written down waits.
        var local = library.meetings.filter { $0.isProcessing != true && !$0.transcript.isEmpty }.map(MeetingNote.init)
        for (id, date) in library.tombstones {
            if let uuid = UUID(uuidString: id) { local.append(.tombstone(id: uuid, at: date)) }
        }
        let plan = SyncMerge.plan(local: local, remote: remote)
        for note in plan.apply {
            // Never overwrite a meeting that is being written down here right now.
            if let id = UUID(uuidString: note.clientId), MeetingProcessor.shared.isRunning(id) { continue }
            library.applySynced(note)
        }
        for batch in stride(from: 0, to: plan.push.count, by: 50).map({ Array(plan.push[$0..<min($0 + 50, plan.push.count)]) }) {
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["items": batch]))
            let (_, status, _) = try await request("PUT", "/v1/sync/meetings", body: body)
            if status == 403 { setHistory(false); return }
            guard (200...299).contains(status) else { throw SyncError.server }
        }
    }

    // MARK: - Network

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
                         headers: [String: String] = [:]) async throws -> (Data, Int, [String: String]) {
        let startedIn = generation
        let (data, status, responseHeaders) = try await HumAccount.shared.callWithHeaders(
            method, path, query: query, body: body, headers: headers)
        // The account changed while this was on its way: drop the answer.
        guard generation == startedIn else { throw SyncError.signedOut }
        if status == 401 {
            await HumAccount.shared.refresh()
            throw SyncError.signedOut
        }
        return (data, status, responseHeaders)
    }

    enum SyncError: LocalizedError {
        case server, signedOut

        var errorDescription: String? {
            switch self {
            case .server: return "Couldn't sync. Hum tries again later."
            case .signedOut: return "Sign in to Hum again to sync."
            }
        }
    }

    #if DEBUG
    func setPreview(_ status: Status, history: Bool) {
        self.status = status
        historyEnabled = history
    }
    #endif
}
