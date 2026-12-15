import Foundation
import Combine

nonisolated struct HistoryStatsEntry: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    let wordCount: Int
    let duration: TimeInterval
    // Optional so existing persisted JSON (which lacks these keys) decodes unchanged.
    var provider: String? = nil
    var estimatedCostUSD: Double? = nil
}

nonisolated struct HistoryItem: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    var transcript: String {
        didSet {
            if transcript != oldValue { wordCount = Self.countWords(in: transcript) }
        }
    }
    var duration: TimeInterval
    let audioFileURL: URL?
    var modelUsed: String?
    var transcriptionTime: TimeInterval?
    // Optional so existing persisted JSON decodes unchanged; carry provenance + cost for stats.
    var provider: String? = nil
    var estimatedCostUSD: Double? = nil
    var rawTranscript: String? = nil
    var polishedTranscript: String? = nil
    var summary: String? = nil
    /// Set when transcription failed. The audio is kept so the user can retry from History.
    /// Optional so older persisted JSON decodes unchanged (nil = a normal, successful item).
    var failureReason: String? = nil

    var recordingLanguage: String? = nil
    var isMeeting: Bool? = nil
    var meetingFrame: Int64? = nil
    var queuedRetry: DictationRetry? = nil

    // Meeting details (Meetings page). All optional plain values: persisted history decodes
    // all-or-nothing, so older JSON without these keys must keep loading.
    // Downgrade: an older Hum ignores these keys when reading and drops them the next time it
    // saves that item, so title, event, people and folder are lost. Notes and summary files in
    // the meeting's folder survive a downgrade.
    var title: String? = nil
    var calendarEventID: String? = nil
    var attendees: [String]? = nil
    /// Name of the meetings folder this meeting is filed in; nil means no folder.
    var folder: String? = nil

    private(set) var wordCount = 0
    private(set) var hasAudio = false

    private enum CodingKeys: String, CodingKey {
        case id, date, transcript, duration, audioFileURL, modelUsed, transcriptionTime
        case provider, estimatedCostUSD, rawTranscript, polishedTranscript, summary
        case failureReason, recordingLanguage, queuedRetry, isMeeting, meetingFrame
        case title, calendarEventID, attendees, folder
    }

    mutating func prepareForDisplay(audioExists: Bool? = nil) {
        wordCount = Self.countWords(in: transcript)
        hasAudio = audioExists ?? audioFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private static func countWords(in text: String) -> Int {
        text.components(separatedBy: .whitespacesAndNewlines).count(where: { !$0.isEmpty })
    }

    var isFailed: Bool { failureReason != nil }
    var hasPartialMeetingTranscript: Bool { isMeeting == true && isFailed && !transcript.isEmpty }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    // Keep synthesized value equality. SwiftUI uses id for row identity but needs to
    // distinguish the initial audio checkpoint from later text for that same id.
    var canCopy: Bool { !transcript.isEmpty }

    func recentText(processing: Bool) -> String {
        if canCopy { return transcript }
        if processing { return "Transcribing…" }
        if queuedRetry != nil { return "Waiting to retry" }
        return failureReason ?? "Empty transcription"
    }

    func canRetry(processing: Bool) -> Bool {
        isFailed && !processing && (hasAudio || isMeeting == true)
    }
}

class HistoryService: ObservableObject {
    static let shared = HistoryService()
    
    @Published private(set) var items: [HistoryItem] = []
    @Published private(set) var statsEntries: [HistoryStatsEntry] = [] {
        didSet { statsRevision += 1 }
    }
    private(set) var statsRevision = 0
    /// Failed items currently being re-transcribed.
    @Published private(set) var retryingItemIDs: Set<UUID> = []
    
    nonisolated private static let saveKey = "history_items"
    nonisolated private static let statsSaveKey = "history_stats_entries"
    private let recoveryStore: DictationRecoveryStore
    private var durableIDs: Set<UUID> = []
    private var capturingMeeting: HistoryItem?
    private var deletingIDs: Set<UUID> = []
    private var retryWorker: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?

    private let mixMeeting: @Sendable (URL) async throws -> TimeInterval

    init(store: DictationRecoveryStore = .live, mixMeeting: @escaping @Sendable (URL) async throws -> TimeInterval = { url in
        try await Task.detached(priority: .utility) { try MeetingFiles.mix(at: url) }.value
    }) {
        self.mixMeeting = mixMeeting
        recoveryStore = store
        startupTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                Self.loadSnapshot(from: store)
            }.value
            guard let self else { return }
            let addedItems = items
            let addedStats = statsEntries
            durableIDs = snapshot.durableIDs
            items = addedItems.isEmpty ? snapshot.items : (addedItems + snapshot.items).sorted { $0.date > $1.date }
            statsEntries = addedStats.isEmpty ? snapshot.stats : (addedStats + snapshot.stats).sorted { $0.date > $1.date }
            startupTask = nil
            if snapshot.historyChanged || !addedItems.isEmpty { saveHistory() }
            if snapshot.statsChanged || !addedStats.isEmpty { saveStats() }
            resumeQueuedDictations()
            let interrupted = snapshot.items.filter { $0.isMeeting == true && $0.duration == 0 }
            Task(priority: .utility) {
                for item in interrupted where self.containsDictation(id: item.id) {
                    guard self.retryingItemIDs.insert(item.id).inserted else { continue }
                    defer { self.finishDictation(id: item.id) }
                    do { try await self.prepareMeeting(id: item.id) }
                    catch { await self.failDictation(id: item.id, reason: error.localizedDescription) }
                }
            }
        }
    }

    func waitForStartup() async {
        await startupTask?.value
    }

    /// Create a recoverable entry before transcription begins. While processing, the
    /// same entry is reserved so History cannot start a duplicate transcription.
    func beginDictation(audioURL: URL, duration: TimeInterval, language: String, processing: Bool = true, meetingID: UUID? = nil,
                        meeting details: MeetingDetails? = nil) async throws -> UUID {
        await waitForStartup()
        var item = HistoryItem(
            id: meetingID ?? UUID(), date: .now, transcript: "", duration: duration, audioFileURL: audioURL,
            failureReason: processing ? "Recording saved — retry to transcribe" : "Dictation stopped",
            recordingLanguage: language, isMeeting: meetingID == nil ? nil : true)
        if meetingID != nil, let details {
            item.title = details.title
            item.calendarEventID = details.calendarEventID
            item.attendees = details.attendees.isEmpty ? nil : details.attendees
        }
        item.prepareForDisplay(audioExists: meetingID == nil)
        let checkpoint = item
        let store = recoveryStore
        do {
            try await Self.performRecoveryIO { try store.write(checkpoint) }
            durableIDs.insert(item.id)
        } catch {
            item.failureReason = "Could not save recovery information"
            items.insert(item, at: 0)
            saveHistory()
            throw error
        }
        if processing { retryingItemIDs.insert(item.id) }
        if meetingID != nil {
            capturingMeeting = item
        } else {
            items.insert(item, at: 0)
        }
        return item.id
    }

    func revealStoppedMeeting(id: UUID) {
        guard let item = capturingMeeting, item.id == id else { return }
        capturingMeeting = nil
        items.insert(item, at: 0)
    }

    func finishDictation(id: UUID) {
        retryingItemIDs.remove(id)
    }

    func containsDictation(id: UUID) -> Bool {
        !deletingIDs.contains(id) && items.contains { $0.id == id }
    }

    /// Checkpoint raw text before polish, then replace it in place if polish succeeds.
    @discardableResult
    func saveDictationText(id: UUID, transcript: String, raw: String, outcome: TranscriptionOutcome) async -> Bool {
        guard !deletingIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id }) else { return false }
        var item = items[index]
        item.transcript = transcript
        item.rawTranscript = raw
        item.polishedTranscript = transcript == raw ? nil : transcript
        item.modelUsed = outcome.modelLabel
        item.transcriptionTime = outcome.transcriptionTime
        item.provider = outcome.provider.rawValue
        item.estimatedCostUSD = outcome.estimatedCostUSD
        item.failureReason = nil
        item.queuedRetry = nil
        recordStats(for: item)
        return await persist(item, at: index)
    }

    func failDictation(id: UUID, reason: String, retry: DictationRetry? = nil) async {
        guard !deletingIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id }), items[index].isFailed else { return }
        var item = items[index]
        item.failureReason = reason
        item.queuedRetry = retry
        _ = await persist(item, at: index)
        if retry != nil { resumeQueuedDictations() }
    }

    func recordDictationError(_ error: Error, id: UUID, retryRoute: DictationRetryRoute?) async -> String {
        let transient = (error as? RemoteTranscriptionClient.ClientError)?.allowsBackgroundRetry == true
        let offlineWithoutEngine = !NetworkReachability.shared.isOnline
            && error is TranscriptionCoordinator.CoordinatorError
        if let retryRoute, retryRoute == DictationRetryRoute.current, transient || offlineWithoutEngine {
            let retry = DictationRetry(route: retryRoute, nextAttempt: .now.addingTimeInterval(5))
            await failDictation(id: id, reason: "Waiting to retry transcription", retry: retry)
            return "Audio saved. Hum will retry."
        }
        await failDictation(id: id, reason: error.localizedDescription)
        return "Audio saved. Retry in History."
    }

    func resumeQueuedDictations() {
        guard retryWorker == nil, items.contains(where: { $0.queuedRetry != nil }) else { return }
        retryWorker = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.retryWorker = nil }
            while !Task.isCancelled {
                guard self.items.contains(where: { $0.queuedRetry != nil }) else { return }
                if NetworkReachability.shared.isOnline,
                   !AudioRecordingService.shared.isMicBusy,
                   self.retryingItemIDs.isEmpty,
                   let item = self.items.last(where: {
                       !self.deletingIDs.contains($0.id)
                           && ($0.queuedRetry?.nextAttempt ?? .distantFuture) <= .now
                   }) {
                    await self.retryTranscription(id: item.id, automatically: true)
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @discardableResult
    private func persist(_ item: HistoryItem, at index: Int) async -> Bool {
        items[index] = item
        guard durableIDs.contains(item.id) else {
            saveHistory()
            return true
        }
        let store = recoveryStore
        do {
            try await Self.performRecoveryIO { try store.write(item) }
            return containsDictation(id: item.id)
        } catch {
            AppLogger.warning("Could not update saved dictation", category: AppLogger.transcription)
            return false
        }
    }

    private static let persistenceQueue = DispatchQueue(
        label: "com.speaktype.historyPersistence", qos: .utility)

    /// Submit writes and deletes in the order they were requested on the main actor.
    /// A delete queued after a checkpoint always wins, even if a model is still running.
    /// Meeting notes and summary files use the same queue, so a write requested before a
    /// delete lands before the folder is removed, and one requested after never runs on a
    /// half-deleted meeting.
    nonisolated private static let recoveryQueue = DispatchQueue(
        label: "com.speaktype.dictationRecovery", qos: .userInitiated)

    /// Enqueued synchronously, in call order, before the first suspension.
    static func performRecoveryIO<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            recoveryQueue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    /// Fire-and-forget on the same queue (keeps call order).
    nonisolated static func enqueueRecoveryIO(_ operation: @escaping @Sendable () -> Void) {
        recoveryQueue.async(execute: operation)
    }

    /// Blocking version for app quit, where there is no later turn to finish in.
    nonisolated static func performRecoveryIONow<Value>(_ operation: () throws -> Value) rethrows -> Value {
        try recoveryQueue.sync(execute: operation)
    }

    /// Strips noise tags and trims, but keeps line breaks from polished output.
    nonisolated static func cleanedTranscript(_ text: String) -> String {
        WhisperService.normalizedPreservingLineBreaks(from: text)
    }

    func addItem(transcript: String, duration: TimeInterval, audioFileURL: URL? = nil, modelUsed: String? = nil, transcriptionTime: TimeInterval? = nil, provider: String? = nil, estimatedCostUSD: Double? = nil, rawTranscript: String? = nil, polishedTranscript: String? = nil) {
        let normalizedTranscript = Self.cleanedTranscript(transcript)
        guard !normalizedTranscript.isEmpty else { return }

        let timestamp = Date()
        var newItem = HistoryItem(
            id: UUID(),
            date: timestamp,
            transcript: normalizedTranscript,
            duration: duration,
            audioFileURL: audioFileURL,
            modelUsed: modelUsed,
            transcriptionTime: transcriptionTime,
            provider: provider,
            estimatedCostUSD: estimatedCostUSD,
            rawTranscript: rawTranscript,
            polishedTranscript: polishedTranscript
        )
        newItem.prepareForDisplay(audioExists: audioFileURL != nil)
        let statsEntry = HistoryStatsEntry(
            id: newItem.id,
            date: timestamp,
            wordCount: newItem.wordCount,
            duration: duration,
            provider: provider,
            estimatedCostUSD: estimatedCostUSD
        )
        items.insert(newItem, at: 0) // Newest first
        statsEntries.insert(statsEntry, at: 0)
        saveHistory()
        saveStats()
    }

    /// Save a recording whose transcription failed, keeping its audio for a later retry.
    /// Failed items do not count toward statistics until a retry succeeds.
    @discardableResult
    func addFailedItem(audioFileURL: URL, duration: TimeInterval, errorMessage: String, modelUsed: String? = nil) -> UUID {
        var newItem = HistoryItem(
            id: UUID(),
            date: Date(),
            transcript: "",
            duration: duration,
            audioFileURL: audioFileURL,
            modelUsed: modelUsed,
            transcriptionTime: nil,
            failureReason: errorMessage
        )
        newItem.prepareForDisplay(audioExists: true)
        items.insert(newItem, at: 0)
        saveHistory()
        return newItem.id
    }

    /// Background retries only use the same cloud configuration. A manual retry is
    /// explicit and can use the current settings, e.g. after fixing a missing key.
    func retryTranscription(id: UUID, automatically: Bool = false) async {
        guard !retryingItemIDs.contains(id), !deletingIDs.contains(id),
              let item = items.first(where: { $0.id == id }), item.isFailed,
              let audioURL = item.audioFileURL else { return }

        retryingItemIDs.insert(id)
        defer { retryingItemIDs.remove(id) }
        if item.isMeeting == true {
            await transcribeMeeting(item, automatically: automatically, recognize: recognizeMeetingSegment)
            return
        }
        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: audioURL.path)
        }.value
        guard containsDictation(id: id), !Task.isCancelled else { return }
        guard exists else {
            await failDictation(id: id, reason: "Audio file missing")
            return
        }

        if automatically {
            guard let queued = item.queuedRetry, queued.route == DictationRetryRoute.current else {
                await failDictation(id: id, reason: "Transcription settings changed — retry from History")
                return
            }
        }

        let language = item.recordingLanguage
            ?? UserDefaults.standard.string(forKey: "transcriptionLanguage") ?? "auto"
        do {
            let outcome: TranscriptionOutcome
            if automatically, let provider = TranscriptionModeUserDefaults.selectedRemoteProvider,
               let model = TranscriptionModeUserDefaults.selectedRemoteModel {
                outcome = try await RemoteTranscriptionClient(
                    provider: provider, model: model, requiredRetryRoute: item.queuedRetry?.route)
                    .transcribeDetailed(audioFile: audioURL, language: language)
            } else {
                outcome = try await TranscriptionCoordinator.transcribe(audioFile: audioURL, language: language)
            }
            try Task.checkCancellation()
            let raw = Self.cleanedTranscript(outcome.text)
            guard !raw.isEmpty else {
                await failDictation(id: id, reason: "No speech detected")
                return
            }
            _ = await saveDictationText(id: id, transcript: raw, raw: raw, outcome: outcome)
            // A delayed result can arrive after the user changed writing-polish preferences.
            // Only a user-initiated retry runs the current polish configuration.
            guard !automatically, !Task.isCancelled, containsDictation(id: id) else { return }
            let finalText = Self.cleanedTranscript(
                await TranscriptionFinalizer.finalizeTranscript(rawTranscript: raw))
            if !Task.isCancelled, !finalText.isEmpty, finalText != raw {
                await saveDictationText(id: id, transcript: finalText, raw: raw, outcome: outcome)
            }
        } catch is CancellationError {
            return
        } catch {
            if automatically, var retry = item.queuedRetry,
               (error as? RemoteTranscriptionClient.ClientError)?.allowsBackgroundRetry == true,
               retry.backOff() {
                await failDictation(id: id, reason: "Waiting to retry transcription", retry: retry)
            } else {
                await failDictation(id: id, reason: error.localizedDescription)
            }
        }
    }

    /// Also runs on manual retry after an interrupted capture or mix.
    func prepareMeeting(id: UUID) async throws {
        guard let item = items.first(where: { $0.id == id }), let url = item.audioFileURL else { throw CancellationError() }
        let duration = try await mixMeeting(url)
        guard !deletingIDs.contains(id), let index = items.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        var saved = items[index]
        saved.duration = duration
        saved.prepareForDisplay(audioExists: true)
        saved.failureReason = "Meeting audio saved. Retry to transcribe."
        guard await persist(saved, at: index) else { throw MeetingAudioError(message: "Could not checkpoint meeting.") }
    }

    private func recognizeMeetingSegment(_ segment: URL, language: String, automaticRoute: DictationRetryRoute?) async throws -> TranscriptionOutcome {
        if let route = automaticRoute {
            guard route == DictationRetryRoute.current,
                  let provider = TranscriptionModeUserDefaults.selectedRemoteProvider,
                  let model = TranscriptionModeUserDefaults.selectedRemoteModel else {
                throw RemoteTranscriptionClient.ClientError.settingsChanged
            }
            return try await RemoteTranscriptionClient(provider: provider, model: model, requiredRetryRoute: route)
                .transcribeDetailed(audioFile: segment, language: language)
        }
        return try await TranscriptionCoordinator.transcribe(audioFile: segment, language: language)
    }

    func transcribeMeeting(_ item: HistoryItem, automatically: Bool,
                           recognize: (URL, String, DictationRetryRoute?) async throws -> TranscriptionOutcome) async {
        guard let url = item.audioFileURL else { return }
        let route = automatically ? item.queuedRetry?.route : DictationRetryRoute.current
        var frame = item.meetingFrame ?? 0
        var text = item.transcript
        do {
            if !item.hasAudio || item.duration == 0 { try await prepareMeeting(id: item.id) }
            while containsDictation(id: item.id) {
                try Task.checkCancellation()
                let start = frame
                let segment = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-\(UUID()).m4a")
                defer { try? FileManager.default.removeItem(at: segment) }
                let range = try await Task.detached(priority: .utility) {
                    try MeetingFiles.segment(from: url, startingAt: start, to: segment)
                }.value
                guard containsDictation(id: item.id), !Task.isCancelled else { return }
                let language = item.recordingLanguage ?? "auto"
                let outcome = try await recognize(segment, language, automatically ? route : nil)
                guard containsDictation(id: item.id), let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                let previous = items[index]
                let part = Self.cleanedTranscript(outcome.text)
                if !part.isEmpty { text = text.isEmpty ? part : text + "\n" + part }
                var saved = previous
                saved.transcript = text
                saved.rawTranscript = text
                saved.modelUsed = outcome.modelLabel
                saved.provider = outcome.provider.rawValue
                saved.transcriptionTime = (saved.transcriptionTime ?? 0) + outcome.transcriptionTime
                if let cost = outcome.estimatedCostUSD { saved.estimatedCostUSD = (saved.estimatedCostUSD ?? 0) + cost }
                saved.meetingFrame = range.last && text.isEmpty ? 0 : range.end
                saved.failureReason = range.last ? (text.isEmpty ? "No speech detected" : nil) : "Meeting partially transcribed"
                saved.queuedRetry = range.last ? nil : saved.queuedRetry
                guard await persist(saved, at: index) else {
                    if let current = items.firstIndex(where: { $0.id == item.id }) {
                        items[current] = previous
                        items[current].failureReason = "Could not checkpoint transcript. Retry in History."
                    }
                    return
                }
                if range.last {
                    if !text.isEmpty { recordStats(for: saved) }
                    return
                }
                frame = range.end
            }
        } catch is CancellationError {
            return
        } catch {
            if automatically, var retry = item.queuedRetry,
               (error as? RemoteTranscriptionClient.ClientError)?.allowsBackgroundRetry == true,
               retry.backOff() {
                await failDictation(id: item.id, reason: "Waiting to retry transcription", retry: retry)
            } else {
                _ = await recordDictationError(error, id: item.id, retryRoute: route)
            }
        }
    }

    private func recordStats(for item: HistoryItem) {
        statsEntries.removeAll { $0.id == item.id }
        statsEntries.append(
            HistoryStatsEntry(
                id: item.id, date: item.date, wordCount: item.wordCount,
                duration: item.duration, provider: item.provider, estimatedCostUSD: item.estimatedCostUSD)
        )
        statsEntries.sort { $0.date > $1.date }
        saveStats()
    }

    /// Most recent successful transcript, for "Paste last transcript".
    var lastTranscript: HistoryItem? {
        items.first(where: { !$0.isFailed && !$0.transcript.isEmpty })
    }

    var lastTranscriptText: String? { lastTranscript?.transcript }

    func setPolishedTranscript(_ text: String, for id: UUID) async {
        guard !deletingIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.polishedTranscript = text
        item.transcript = text
        await persist(item, at: index)
    }

    /// Change a meeting's own details (title, folder) and save them the same way as its transcript.
    @discardableResult
    func updateMeeting(id: UUID, _ change: (inout HistoryItem) -> Void) async -> Bool {
        guard !deletingIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id && $0.isMeeting == true }) else { return false }
        var item = items[index]
        change(&item)
        return await persist(item, at: index)
    }

    func setSummary(_ text: String, for id: UUID) async {
        guard !deletingIDs.contains(id),
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.summary = text
        await persist(item, at: index)
    }
    
    func deleteItem(id: UUID, deleteAudioFile: Bool = true) async {
        await waitForStartup()
        guard let item = items.first(where: { $0.id == id }) else { return }
        await delete([item], deleteAudioFile: deleteAudioFile, preserveStats: false)
    }

    func clearAll() async {
        await waitForStartup()
        await delete(items, deleteAudioFile: true, preserveStats: true)
    }

    private func delete(_ candidates: [HistoryItem], deleteAudioFile: Bool, preserveStats: Bool) async {
        let candidates = candidates.filter { deletingIDs.insert($0.id).inserted }
        guard !candidates.isEmpty else { return }
        let store = recoveryStore
        let checkpoints = durableIDs
        let removed: Set<UUID>
        do {
            removed = try await Self.performRecoveryIO {
                Self.removeFiles(for: candidates, checkpoints: checkpoints,
                                 store: store, deleteAudioFile: deleteAudioFile)
            }
        } catch {
            removed = []
        }
        deletingIDs.subtract(candidates.map(\.id))
        if removed.count != candidates.count {
            AppLogger.warning("Could not remove saved dictation", category: AppLogger.transcription)
        }
        items.removeAll { removed.contains($0.id) }
        durableIDs.subtract(removed)
        if !preserveStats { statsEntries.removeAll { removed.contains($0.id) } }
        saveHistory()
        if !preserveStats { saveStats() }
    }

    nonisolated private static func removeFiles(
        for candidates: [HistoryItem], checkpoints: Set<UUID>,
        store: DictationRecoveryStore, deleteAudioFile: Bool
    ) -> Set<UUID> {
        Set(candidates.compactMap { item in
            if checkpoints.contains(item.id) {
                do { try store.remove(id: item.id) } catch { return nil }
            }
            if deleteAudioFile {
                // A meeting's folder holds its audio pieces, notes and summary: always remove
                // it, even when the saved audio path points somewhere else.
                let meetingFolder = MeetingFiles.mixURL(id: item.id).deletingLastPathComponent()
                if item.isMeeting == true {
                    try? FileManager.default.removeItem(at: meetingFolder)
                }
                if let url = item.audioFileURL,
                   url.deletingLastPathComponent().standardizedFileURL != meetingFolder.standardizedFileURL {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            return item.id
        })
    }

    func totalWordCount() -> Int {
        statsEntries.reduce(0) { $0 + $1.wordCount }
    }
    
    func transcriptionCount(since startDate: Date? = nil) -> Int {
        filteredStatsEntries(since: startDate).count
    }
    
    func totalDuration(since startDate: Date? = nil) -> TimeInterval {
        filteredStatsEntries(since: startDate).reduce(0) { $0 + $1.duration }
    }
    
    func wordCount(on day: Date, calendar: Calendar = .current) -> Int {
        let startOfDay = calendar.startOfDay(for: day)
        return statsEntries
            .filter { calendar.isDate($0.date, inSameDayAs: startOfDay) }
            .reduce(0) { $0 + $1.wordCount }
    }
    
    func statsEntries(since startDate: Date) -> [HistoryStatsEntry] {
        filteredStatsEntries(since: startDate)
    }
    
    private func saveHistory() {
        guard startupTask == nil else { return }
        let snapshot = items.filter { !durableIDs.contains($0.id) }
        let key = Self.saveKey
        Self.persistenceQueue.async {
            Self.encodeAndStore(snapshot, forKey: key)
        }
    }

    private func saveStats() {
        guard startupTask == nil else { return }
        let snapshot = statsEntries
        let key = Self.statsSaveKey
        Self.persistenceQueue.async {
            Self.encodeAndStore(snapshot, forKey: key)
        }
    }

    nonisolated private static func encodeAndStore<T: Encodable>(_ value: T, forKey key: String) {
        if let encoded = try? JSONEncoder().encode(value) {
            AppStorageIsolation.historyDefaults.set(encoded, forKey: key)
        }
    }
    
    private nonisolated struct Snapshot {
        let items: [HistoryItem]
        let stats: [HistoryStatsEntry]
        let durableIDs: Set<UUID>
        let historyChanged: Bool
        let statsChanged: Bool
    }

    nonisolated private static func loadSnapshot(from store: DictationRecoveryStore) -> Snapshot {
        let defaults = AppStorageIsolation.historyDefaults
        let decoder = JSONDecoder()
        let decoded = defaults.data(forKey: saveKey)
            .flatMap { try? decoder.decode([HistoryItem].self, from: $0) } ?? []
        var historyChanged = false
        let legacy = decoded.compactMap { entry -> HistoryItem? in
            var item = entry
            if !item.isFailed {
                let normalized = cleanedTranscript(item.transcript)
                if normalized != item.transcript { historyChanged = true }
                guard !normalized.isEmpty else {
                    historyChanged = true
                    return nil
                }
                if normalized != item.transcript { item.transcript = normalized }
            }
            item.prepareForDisplay()
            return item
        }

        let restored = store.load().map { entry in
            var item = entry
            item.prepareForDisplay()
            return item
        }
        let ids = Set(restored.map(\.id))
        let items = (legacy.filter { !ids.contains($0.id) } + restored).sorted { $0.date > $1.date }

        let savedStats = defaults.data(forKey: statsSaveKey)
            .flatMap { try? decoder.decode([HistoryStatsEntry].self, from: $0) } ?? []
        let statsIDs = Set(savedStats.map(\.id))
        let missingStats = (savedStats.isEmpty ? items : restored)
            .filter { !$0.isFailed && !statsIDs.contains($0.id) }
            .map {
                HistoryStatsEntry(id: $0.id, date: $0.date, wordCount: $0.wordCount,
                                  duration: $0.duration, provider: $0.provider,
                                  estimatedCostUSD: $0.estimatedCostUSD)
            }
        return Snapshot(items: items, stats: (savedStats + missingStats).sorted { $0.date > $1.date },
                        durableIDs: ids, historyChanged: historyChanged, statsChanged: !missingStats.isEmpty)
    }

    private func filteredStatsEntries(since startDate: Date?) -> [HistoryStatsEntry] {
        guard let startDate else { return statsEntries }
        return statsEntries.filter { $0.date >= startDate }
    }

    /// Total estimated USD spent on cloud transcription in the period (0 when all on-device).
    func totalEstimatedCostUSD(since startDate: Date?) -> Double {
        filteredStatsEntries(since: startDate).compactMap { $0.estimatedCostUSD }.reduce(0, +)
    }

#if DEBUG
    /// Snapshot renderer only: show these items without saving anything.
    /// Only after startup has loaded: startup merges items it finds in memory and saves them,
    /// which must never happen to preview items.
    func showPreviewItems(_ preview: [HistoryItem], processing: Set<UUID> = []) {
        guard DebugSnapshotRenderer.isActive, startupTask == nil else { return }
        items = preview
        retryingItemIDs = processing
    }

    /// True once saved history has been loaded.
    var hasLoaded: Bool { startupTask == nil }

    /// Block until queued background saves have been written (tests read UserDefaults directly).
    func flushPendingSavesForTesting() {
        Self.persistenceQueue.sync {}
    }

    func resetAllDataForTesting() {
        // Never touch real history outside a test run.
        guard AppStorageIsolation.isRunningTests else { return }
        Self.persistenceQueue.sync {}
        items = []
        retryingItemIDs = []
        statsEntries = []
        AppStorageIsolation.historyDefaults.removeObject(forKey: Self.saveKey)
        AppStorageIsolation.historyDefaults.removeObject(forKey: Self.statsSaveKey)
    }
#endif
}


nonisolated struct DashboardHistoryMetrics {
    let wordCount: Int
    let todayCount: Int
    let allTimeCount: Int
    let weeklyData: [(day: String, count: Int)]

    init(entries: [HistoryStatsEntry], now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        var words = 0
        var todayCount = 0
        var dayCounts: [Date: Int] = [:]
        for entry in entries {
            words += entry.wordCount
            if entry.date >= today { todayCount += 1 }
            if entry.date >= weekStart {
                dayCounts[calendar.startOfDay(for: entry.date), default: 0] += 1
            }
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE"
        self.wordCount = words
        self.todayCount = todayCount
        self.allTimeCount = entries.count
        self.weeklyData = (-6...0).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return (String(formatter.string(from: date).prefix(3)), dayCounts[date, default: 0])
        }
    }
}


nonisolated enum StatisticsPeriod: String, CaseIterable, Identifiable {
    case week = "Week"
    case month = "Month"
    case year = "Year"

    var id: String { rawValue }

    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .year: 365
        }
    }
}

nonisolated struct DailyWordCount: Identifiable {
    var id: Date { date }
    let date: Date
    let wordCount: Int
    let dateString: String
}

nonisolated struct HistoryPeriodMetrics {
    let buckets: [DailyWordCount]
    let transcriptionCount: Int
    let totalDuration: TimeInterval
    let totalCost: Double
    let totalWords: Int
    let bestDay: Int

    static let empty = Self(entries: [], period: .week, now: .now)

    var dailyAverage: Int { buckets.isEmpty ? 0 : totalWords / buckets.count }
    var averageWordsPerTranscription: Int {
        transcriptionCount == 0 ? 0 : totalWords / transcriptionCount
    }

    init(entries: [HistoryStatsEntry], period: StatisticsPeriod, now: Date, calendar: Calendar = .current) {
        let start = calendar.date(byAdding: .day, value: 1 - period.days, to: now) ?? now
        let unit: Calendar.Component = period == .year ? .month : .day
        func bucket(for date: Date) -> Date {
            calendar.dateInterval(of: unit, for: date)?.start ?? calendar.startOfDay(for: date)
        }
        let lastBucket = bucket(for: now)
        var counts: [Date: Int] = [:]
        var notes = 0
        var duration: TimeInterval = 0
        var cost = 0.0
        for entry in entries where entry.date >= start {
            notes += 1
            duration += entry.duration
            cost += entry.estimatedCostUSD ?? 0
            counts[bucket(for: entry.date), default: 0] += entry.wordCount
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = unit == .month ? "MMM" : "MMM d"
        var date = bucket(for: start)
        var buckets: [DailyWordCount] = []
        while date <= lastBucket {
            buckets.append(DailyWordCount(date: date, wordCount: counts[date, default: 0],
                                          dateString: formatter.string(from: date)))
            guard let next = calendar.date(byAdding: unit, value: 1, to: date), next > date else { break }
            date = bucket(for: next)
        }
        self.buckets = buckets
        self.transcriptionCount = notes
        self.totalDuration = duration
        self.totalCost = cost
        self.totalWords = buckets.reduce(0) { $0 + $1.wordCount }
        self.bestDay = buckets.map(\.wordCount).max() ?? 0
    }
}
