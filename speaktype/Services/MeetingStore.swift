import Combine
import Foundation
import os

/// The Meetings page's view of recorded meetings. Meetings stay History items (`isMeeting`);
/// this adds folders, notes and summaries. Notes and summaries are plain files in the
/// meeting's own folder next to its audio, never in the history preferences blob.
@MainActor
final class MeetingStore: ObservableObject {
    static let shared = MeetingStore()

    /// Folder names the user created, in the order they were made. Folders that only exist
    /// on a meeting (`HistoryItem.folder`) are listed too, so nothing is ever hidden.
    @Published private(set) var folderNames: [String] = []

    let history: HistoryService
    private let defaults: UserDefaults
    private let root: URL
    private var cancellable: AnyCancellable?

    nonisolated static let foldersKey = "meeting_folders"
    nonisolated static let notesFileName = "notes.md"
    nonisolated static let summaryFileName = "summary.md"

    init(history: HistoryService = .shared,
         defaults: UserDefaults = AppStorageIsolation.historyDefaults,
         root: URL = MeetingFiles.recordings) {
        self.history = history
        self.defaults = defaults
        self.root = root
        folderNames = defaults.stringArray(forKey: Self.foldersKey) ?? []
        // Re-publish History changes so meeting lists update with transcripts and retries.
        cancellable = history.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: - Meetings

    /// Saved meetings, newest first.
    var meetings: [HistoryItem] { history.items.filter { $0.isMeeting == true } }

    func meeting(id: UUID) -> HistoryItem? {
        history.items.first { $0.id == id && $0.isMeeting == true }
    }

    func isProcessing(_ item: HistoryItem) -> Bool {
        history.retryingItemIDs.contains(item.id) || item.queuedRetry != nil
    }

    func rename(id: UUID, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        await history.updateMeeting(id: id) { $0.title = trimmed.isEmpty ? nil : trimmed }
    }

    func move(id: UUID, toFolder folder: String?) async {
        let name = folder.map(Self.cleanFolderName)
        if let name, !name.isEmpty { addFolder(name) }
        await history.updateMeeting(id: id) { $0.folder = (name?.isEmpty ?? true) ? nil : name }
    }

    /// Deletes the meeting and, on the same queue as every notes and summary write, its folder.
    func delete(id: UUID) async {
        await history.deleteItem(id: id)
        guard !history.containsDictation(id: id) else { return }
        let folder = Self.folderURL(id: id, root: root)
        _ = try? await HistoryService.performRecoveryIO {
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// False once a delete has started: no file may be written for it after that.
    func canWriteFiles(for id: UUID) -> Bool {
        history.containsDictation(id: id) && meeting(id: id) != nil
    }

    // MARK: - Folders

    /// All folder names: the ones created here plus any a meeting still points to.
    var allFolders: [String] { Self.folders(created: folderNames, meetings: meetings) }

    @discardableResult
    func addFolder(_ raw: String) -> String? {
        let name = Self.cleanFolderName(raw)
        guard !name.isEmpty else { return nil }
        if let existing = allFolders.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return existing
        }
        folderNames.append(name)
        defaults.set(folderNames, forKey: Self.foldersKey)
        return name
    }

    nonisolated static func cleanFolderName(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }

    nonisolated static func folders(created: [String], meetings: [HistoryItem]) -> [String] {
        var names = created
        for folder in meetings.compactMap(\.folder) where !folder.isEmpty
            && !names.contains(where: { $0.caseInsensitiveCompare(folder) == .orderedSame }) {
            names.append(folder)
        }
        return names
    }

    nonisolated static func count(in folder: String, meetings: [HistoryItem]) -> Int {
        meetings.count { $0.folder?.caseInsensitiveCompare(folder) == .orderedSame }
    }

    // MARK: - Search

    /// Meetings whose title, people or transcript contain every word of the query.
    /// Case and accents are ignored, so "forslag" finds "förslag".
    nonisolated static func search(_ meetings: [HistoryItem], query: String) -> [HistoryItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return meetings }
        return meetings.filter { item in
            let haystack = [item.title ?? "", item.transcript, (item.attendees ?? []).joined(separator: " ")]
                .joined(separator: "\n")
            return words.allSatisfy {
                haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    nonisolated static func displayTitle(_ item: HistoryItem) -> String {
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Meeting" : title
    }

    // MARK: - Notes and summary files

    nonisolated static func folderURL(id: UUID, root: URL) -> URL {
        root.appendingPathComponent("Meeting-\(id.uuidString)", isDirectory: true)
    }

    func notesURL(id: UUID) -> URL { Self.folderURL(id: id, root: root).appendingPathComponent(Self.notesFileName) }
    func summaryURL(id: UUID) -> URL { Self.folderURL(id: id, root: root).appendingPathComponent(Self.summaryFileName) }

    nonisolated enum FileError: LocalizedError, Equatable {
        case meetingGone

        var errorDescription: String? { "This meeting was deleted." }
    }

    // Every read and write below runs on History's recovery queue, the same serial queue that
    // deletes meetings. Writes are enqueued in call order on the main actor, so the latest
    // notes always land last, and a write never recreates a deleted meeting's folder.

    /// "" when there are no notes yet. Throws when the file exists but can't be read, so the
    /// caller can keep it untouched instead of saving over it.
    func loadNotes(id: UUID) async throws -> String {
        #if DEBUG
            if let preview = previewNotes[id] { return preview }
        #endif
        let url = notesURL(id: id)
        return try await HistoryService.performRecoveryIO { try Self.readTextFile(at: url) } ?? ""
    }

    func saveNotes(_ text: String, id: UUID) async throws {
        guard canWriteFiles(for: id) else { throw FileError.meetingGone }
        let url = notesURL(id: id)
        try await HistoryService.performRecoveryIO { try Self.writeText(text, to: url) }
    }

    /// For leaving the page: queued right away, in order, without waiting.
    func saveNotesInBackground(_ text: String, id: UUID) {
        guard canWriteFiles(for: id) else { return }
        let url = notesURL(id: id)
        HistoryService.enqueueRecoveryIO {
            do { try Self.writeText(text, to: url) } catch {
                AppLogger.app.error("Meeting notes not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// For app quit: written before this returns.
    func saveNotesNow(_ text: String, id: UUID) {
        guard canWriteFiles(for: id) else { return }
        let url = notesURL(id: id)
        do { try HistoryService.performRecoveryIONow { try Self.writeText(text, to: url) } } catch {
            AppLogger.app.error("Meeting notes not saved at quit: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// nil when there is no summary file. Throws when it exists but can't be read, so the
    /// caller never offers to write a new one over it.
    func loadSummary(id: UUID) async throws -> String? {
        #if DEBUG
            if let preview = previewSummary[id] { return preview }
        #endif
        let url = summaryURL(id: id)
        let text = try await HistoryService.performRecoveryIO { try Self.readTextFile(at: url) }
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Never replaces a summary file that exists but can't be read.
    func saveSummary(_ text: String, id: UUID) async throws {
        guard canWriteFiles(for: id) else { throw FileError.meetingGone }
        let url = summaryURL(id: id)
        try await HistoryService.performRecoveryIO {
            _ = try Self.readTextFile(at: url)
            try Self.writeText(text, to: url)
        }
    }

    /// Writes a summary of the meeting's transcript with the cleanup model set in AI Models.
    func writeSummary(id: UUID) async throws -> String {
        guard let item = meeting(id: id) else { throw FileError.meetingGone }
        let transcript = item.rawTranscript ?? item.transcript
        let summary = try await TranscriptionFinalizer.summarizeTranscript(transcript)
        // The model can take minutes: the meeting may have been deleted meanwhile.
        guard canWriteFiles(for: id) else { throw FileError.meetingGone }
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OllamaPolishClient.ClientError.emptyResponse }
        try await saveSummary(text, id: id)
        return text
    }

    /// nil when the file does not exist; throws when it exists but can't be read as text.
    nonisolated static func readTextFile(at url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    /// Atomic write into the meeting's existing folder. Never creates the folder: if the
    /// meeting was deleted, the write fails instead of bringing the folder back.
    nonisolated static func writeText(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    // MARK: - Export

    nonisolated static func markdown(for item: HistoryItem, summary: String?, notes: String?) -> String {
        var lines = ["# \(displayTitle(item))", "", metaLine(for: item)]
        if let people = item.attendees, !people.isEmpty {
            lines += ["", "People: \(people.joined(separator: ", "))"]
        }
        if let summary, !summary.isEmpty { lines += ["", "## Summary", "", summary] }
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            lines += ["", "## My notes", "", notes]
        }
        let transcript = item.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !transcript.isEmpty {
            lines += ["", "## Transcript", "", paragraphs(in: transcript).joined(separator: "\n\n")]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Times as History shows them (the Mac's 12 or 24 hour setting).
    nonisolated static func timeLabel(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// The date in the Mac's own long format, with the weekday ("Tuesday, 8 December 2026").
    nonisolated static func dateLabel(_ date: Date) -> String {
        date.formatted(date: .complete, time: .omitted)
    }

    /// "<date> · 11:00–11:52 · 52 min"
    nonisolated static func metaLine(for item: HistoryItem, calendar: Calendar = .current) -> String {
        var parts = [dateLabel(item.date)]
        let start = timeLabel(item.date)
        if item.duration > 0 {
            let end = timeLabel(item.date.addingTimeInterval(item.duration))
            parts.append("\(start)–\(end)")
            parts.append(durationLabel(item.duration))
        } else {
            parts.append(start)
        }
        return parts.joined(separator: " · ")
    }

    /// "52 min", "1 h 5 min", "under 1 min".
    nonisolated static func durationLabel(_ duration: TimeInterval) -> String {
        let minutes = Int((duration / 60).rounded())
        if minutes < 1 { return "under 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// The transcript as plain paragraphs (one per saved line, blank lines dropped).
    nonisolated static func paragraphs(in transcript: String) -> [String] {
        transcript.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Snapshot previews

    #if DEBUG
        private var previewNotes: [UUID: String] = [:]
        private var previewSummary: [UUID: String] = [:]

        func showPreview(folders: [String], notes: [UUID: String], summaries: [UUID: String]) {
            guard DebugSnapshotRenderer.isActive else { return }
            folderNames = folders
            previewNotes = notes
            previewSummary = summaries
        }

        func previewNotesText(id: UUID) -> String? { previewNotes[id] }
        func previewSummaryText(id: UUID) -> String? { previewSummary[id] }
    #endif
}
