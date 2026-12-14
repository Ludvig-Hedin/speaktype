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
    private enum Key {
        static let known = "humSyncKnown"
        static let uploaded = "humSyncUploadedHistory"
        static let historyEnabled = "humSyncHistoryEnabled"
        static let downloadedWords = "humSyncDownloadedWords"
        static let unverifiedWords = "humSyncUnverifiedWords"
    }

    init(defaults: UserDefaults = AppSettings.store) {
        self.defaults = defaults
        historyEnabled = defaults.bool(forKey: Key.historyEnabled)
        if defaults.object(forKey: Key.unverifiedWords) == nil {
            // Older versions saved a merged dictionary without recording where each word came from.
            let oldWords = known?.dictionary.filter { !$0.value.deleted }.keys
            let current = SettingsSync.words(in: defaults.string(forKey: AppSettings.Key.dictionary) ?? "")
            unverifiedWords = Set(current.filter { oldWords?.contains($0) == true })
        }
    }

    /// Hooks settings and meeting changes up to a quiet, delayed sync.
    func start() {
        AppSettings.shared.onSyncedChange = { [weak self] in
            guard let self else { return }
            let tracked = self.downloadedWords
            let current = Set(SettingsSync.words(in: AppSettings.shared.dictionary))
            let remaining = tracked.intersection(current)
            if remaining != tracked { self.downloadedWords = remaining }
            let unverified = self.unverifiedWords
            if !unverified.isSubset(of: current) { self.unverifiedWords = unverified.intersection(current) }
            self.schedule(after: 2)
        }
        Library.shared.$items
            .map { items in items.filter(\.isMeetingLike).map(\.updatedAt) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.schedule(after: 8) }
            .store(in: &cancellables)
        schedule(after: 0)
    }

    func resetAccount() {
        scheduled?.cancel()
        revision = nil
        let settings = AppSettings.shared
        let kept = SettingsSync.removingWords(from: settings.dictionary, matching: downloadedWords)
        if kept != settings.dictionary { settings.applyRemote { $0.dictionary = kept } }
        defaults.removeObject(forKey: Key.downloadedWords)
        defaults.removeObject(forKey: Key.known)
        defaults.removeObject(forKey: Key.uploaded)
        setHistory(false)
        status = .idle
        Library.shared.forgetSynced()
    }

    func dictationAdded() {
        if historyEnabled { schedule(after: 10) }
    }

    func schedule(after seconds: Double) {
        guard HumAccount.shared.accountID != nil else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self else { return }
            // Debouncing new edits must not cancel an in-flight upload.
            self.scheduled = nil
            await self.syncNow()
        }
    }

    func syncNow() async {
        guard HumAccount.shared.accountID != nil else { return }
        guard !running else {
            again = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            again = false
            let session = HumAccount.shared.sessionID
            guard let accountID = HumAccount.shared.accountID else { return }
            status = .syncing
            do {
                try await settingsRound(session: session)
                if historyEnabled, !again {
                    try await historyRound(session: session)
                    try await meetingsRound(session: session, accountID: accountID)
                }
                if session == HumAccount.shared.sessionID, !again { status = .synced(Date()) }
            } catch {
                if session == HumAccount.shared.sessionID {
                    status = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't sync. Hum tries again later.")
                }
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

    private var downloadedWords: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.downloadedWords) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.downloadedWords) }
    }

    private var unverifiedWords: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.unverifiedWords) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.unverifiedWords) }
    }

    private var dictionaryForSync: String {
        SettingsSync.removingWords(from: AppSettings.shared.dictionary, matching: unverifiedWords)
    }

    private func settingsRound(session: UUID) async throws {
        let blocked = Set(unverifiedWords.map { $0.lowercased() })
        let baseline = known.map { document in
            var document = document
            document.dictionary = document.dictionary.filter { !blocked.contains($0.key.lowercased()) }
            return document
        }
        // The first time, this iPhone's defaults must not beat what the account already has.
        let now = baseline == nil ? 1 : (Date().timeIntervalSince1970 * 1000).rounded()
        let valuesAtStart = currentValues()
        let dictionaryAtStart = dictionaryForSync
        let local = SettingsSync.stamp(known: baseline ?? SyncDocument(), values: valuesAtStart,
                                       dictionaryText: dictionaryAtStart, now: now)
        let (data, status, headers) = try await request("GET", "/v1/sync", session: session)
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
            let (merged, putStatus, _) = try await request("PUT", "/v1/sync", session: session, body: trimmed)
            guard (200...299).contains(putStatus), let result = try? JSONDecoder().decode(SyncDocument.self, from: merged) else {
                throw SyncError.server
            }
            remote = result
        }
        let merged = SettingsSync.merge(local: local, remote: remote)
        let rebased = SettingsSync.replayEdits(on: merged, from: valuesAtStart, to: currentValues(),
                                             from: dictionaryAtStart, to: dictionaryForSync,
                                             now: (Date().timeIntervalSince1970 * 1000).rounded())
        // Keep the new stamps and tombstones even if the retry has to wait for connectivity.
        known = rebased
        apply(rebased)
        if rebased != merged { again = true }
        setHistory(merged.historyEnabled ?? false)
    }

    private func apply(_ merged: SyncDocument) {
        let settings = AppSettings.shared
        let text = SettingsSync.dictionaryText(current: settings.dictionary, merged: merged, keeping: unverifiedWords)
        downloadedWords = SettingsSync.downloadedWords(previous: settings.dictionary, applied: text,
                                                       tracked: downloadedWords)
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
        guard HumAccount.shared.accountID != nil else { return }
        let session = HumAccount.shared.sessionID
        let previous = historyEnabled
        setHistory(enabled)
        do {
            var headers: [String: String] = [:]
            if let revision { headers["X-Hum-History-Revision"] = revision }
            let now = (Date().timeIntervalSince1970 * 1000).rounded()
            let (_, status, _) = try await request("PUT", "/v1/sync", session: session,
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
            guard session == HumAccount.shared.sessionID else { return }
            setHistory(previous)
            status = .failed("Couldn't change history sync. Try again.")
        }
    }

    // MARK: - Dictation history

    private var uploaded: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.uploaded) ?? []) }
        set { defaults.set(Array(newValue), forKey: Key.uploaded) }
    }

    private func historyRound(session: UUID) async throws {
        var remoteIDs = Set<String>()
        var incoming: [HistoryNote] = []
        var cursor: String?
        var pages = 0
        repeat {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let (data, status, _) = try await request("GET", "/v1/sync/history", session: session, query: query)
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
            let (_, status, _) = try await request("POST", "/v1/sync/history", session: session, body: body)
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

    private func meetingsRound(session: UUID, accountID: String) async throws {
        var remote: [MeetingNote] = []
        var cursor: String?
        var pages = 0
        repeat {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let (data, status, _) = try await request("GET", "/v1/sync/meetings", session: session, query: query)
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
        library.reconcileDeletedDownloads(accountID: accountID)
        // Only finished meetings travel; one still being written down waits.
        var local = library.meetings.filter {
            $0.canSyncMeeting(with: accountID) && $0.isProcessing != true && !$0.transcript.isEmpty
        }.map(MeetingNote.init)
        for (id, date) in library.tombstones {
            if let uuid = UUID(uuidString: id) { local.append(.tombstone(id: uuid, at: date)) }
        }
        let plan = SyncMerge.plan(local: local, remote: remote)
        for note in plan.apply {
            // Never overwrite a meeting that is being written down here right now.
            if let id = UUID(uuidString: note.clientId), MeetingProcessor.shared.isRunning(id) { continue }
            library.applySynced(note, accountID: accountID)
        }
        for batch in stride(from: 0, to: plan.push.count, by: 50).map({ Array(plan.push[$0..<min($0 + 50, plan.push.count)]) }) {
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["items": batch]))
            let (_, status, _) = try await request("PUT", "/v1/sync/meetings", session: session, body: body)
            if status == 403 { setHistory(false); return }
            guard (200...299).contains(status) else { throw SyncError.server }
        }
    }

    // MARK: - Network

    private func request(_ method: String, _ path: String, session: UUID, query: [URLQueryItem] = [], body: Any? = nil,
                         headers: [String: String] = [:]) async throws -> (Data, Int, [String: String]) {
        let account = HumAccount.shared
        guard account.sessionID == session else { throw SyncError.signedOut }
        let (data, status, responseHeaders) = try await account.callWithHeaders(method, path, query: query,
                                                                                body: body, headers: headers)
        // The account changed while this was on its way: drop the answer.
        guard account.sessionID == session else { throw SyncError.signedOut }
        if status == 401 {
            await account.refresh()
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
