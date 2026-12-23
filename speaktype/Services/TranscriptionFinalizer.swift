import Foundation
import OSLog

/// Single place that turns Whisper output into what we paste, save, and show—after optional writing polish.
enum TranscriptionFinalizer {

    /// "Patty, P-A-T-I" becomes "Pati", with writing polish on or off. History keeps what was heard.
    static func withSpelledWords(_ transcript: String) async -> String {
        let dictionary = DictationHints.keywords(
            in: UserDefaults.standard.string(forKey: DictationHints.dictionaryKey) ?? "")
        // Off the main thread: a long imported recording takes a moment.
        return await Task.detached(priority: .userInitiated) {
            SpelledWords.apply(to: transcript, dictionary: dictionary)
        }.value
    }

    static func finalizeTranscript(rawTranscript: String) async -> String {
        let configuration = WritingPolishConfiguration.loadFromUserDefaults()
        return await polish(await withSpelledWords(rawTranscript), configuration: configuration)
    }

    /// Interactive dictation has a single deadline across cloud cleanup and any local fallback.
    /// Manual cleanup and imports keep their existing request timeouts.
    static func finalizeDictation(
        rawTranscript: String, onPolish: @escaping @MainActor @Sendable () -> Void
    ) async -> String {
        let rawTranscript = await withSpelledWords(rawTranscript)
        let configuration = WritingPolishConfiguration.loadFromUserDefaults()
        guard configuration.isEnabled else { return rawTranscript }
        // A local Ollama model may need to load from disk after idling, so it gets more time.
        // Cloud cleanup time grows with length (about 11 ms a word); a 5-minute prompt needs
        // more than 8 s, and the paid result was being thrown away for the raw text.
        let words = rawTranscript.split(whereSeparator: \.isWhitespace).count
        let budget: Duration = configuration.cleanupProvider.isRemote
            ? .milliseconds(min(30_000, 8_000 + 12 * words))
            : .seconds(30)
        return await AppActivity.shared.track {
            await polishWithinBudget(rawTranscript: rawTranscript, budget: budget) {
                if WritingPolishService.willPolish(configuration: configuration) {
                    await MainActor.run {
                        if !Task.isCancelled { onPolish() }
                    }
                }
                return await WritingPolishService.polish(rawTranscript: rawTranscript, configuration: configuration)
            }
        }
    }

    static func polishWithinBudget(
        rawTranscript: String, budget: Duration,
        polish: @escaping @Sendable () async -> String
    ) async -> String {
        let deadline = ContinuousClock.now + budget
        // Let the caller continue even if a provider is slow to acknowledge cancellation.
        // Neither task writes to History or pastes, so late results are safe to drop.
        let (results, result) = AsyncStream<String?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let text = await polish()
            result.yield(ContinuousClock.now < deadline && !Task.isCancelled ? text : nil)
            result.finish()
        }
        let timeout = Task.detached(priority: .userInitiated) {
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            result.yield(nil)
            result.finish()
        }
        defer {
            result.finish()
            worker.cancel()
            timeout.cancel()
        }
        var iterator = results.makeAsyncIterator()
        let first = await iterator.next() ?? nil
        if first == nil, !Task.isCancelled {
            AppLogger.transcription.notice("Dictation cleanup deadline reached; using raw transcript")
        }
        return first ?? rawTranscript
    }

    static func willPolishNextTranscript() async -> Bool {
        let configuration = WritingPolishConfiguration.loadFromUserDefaults()
        return await Task.detached {
            WritingPolishService.willPolish(configuration: configuration)
        }.value
    }

    static func summarizeTranscript(_ transcript: String) async throws -> String {
        try await summarizeTranscript(transcript, configuration: .loadFromUserDefaults())
    }

    static func summarizeTranscript(_ transcript: String, configuration: WritingPolishConfiguration) async throws -> String {
        try await AppActivity.shared.track {
            try await runSummary(transcript, configuration: configuration)
        }
    }

    private static func runSummary(_ transcript: String, configuration: WritingPolishConfiguration) async throws -> String {
        let provider = WritingPolishService.effectiveProvider(configuration)
        if provider == .ollama {
            // Local cleanup set in AI Models: summarize with the same Ollama model.
            let model = configuration.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { throw RemoteCleanupClient.CleanupError.missingKey }
            // Sized context; a transcript too long for one request is summarized in parts.
            let worker = Task.detached(priority: .userInitiated) {
                try await OllamaSummary.summarize(transcript, configuration: configuration, model: model)
            }
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
        guard provider.isRemote, provider.hasKey() else {
            throw RemoteCleanupClient.CleanupError.missingKey
        }
        return try await RemoteCleanupClient.summarize(
            provider: provider,
            modelID: configuration.cleanupModelID,
            transcript: transcript
        )
    }

    static func polishTranscriptOnDemand(_ transcript: String) async -> String {
        var configuration = WritingPolishConfiguration.loadFromUserDefaults()
        configuration.isEnabled = true
        return await polish(await withSpelledWords(transcript), configuration: configuration)
    }

    private static func polish(_ transcript: String, configuration: WritingPolishConfiguration) async -> String {
        let worker = Task.detached(priority: .userInitiated) {
            await WritingPolishService.polish(rawTranscript: transcript, configuration: configuration)
        }
        return await AppActivity.shared.track {
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
    }
}
