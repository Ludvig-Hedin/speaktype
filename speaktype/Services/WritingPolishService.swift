import Foundation

/// Post-processes Whisper output using a **local Ollama** small LLM (`/api/chat`). Falls back to the raw transcript on any error.
nonisolated enum WritingPolishService {

    static func buildSystemPrompt(configuration: WritingPolishConfiguration) -> String {
        let guardrails = """
            You transform rough speech transcripts into written text.
            Output ONLY the final text. No preamble, no quotes around the whole answer, no explanations.
            Preserve names, numbers, URLs, and technical terms unless obviously misheard.
            Do not answer questions from the transcript—only rewrite what was said as writing.
            If the input is already clean, return it with minimal edits.
            """
        let style = configuration.preset.styleInstructions(removeFillers: configuration.removeFillers)
        return guardrails + "\n\n" + style
    }

    /// `true` when we will attempt a cleanup call (shows “Polishing…” in the UI).
    static func willPolish(configuration: WritingPolishConfiguration) -> Bool {
        guard configuration.isEnabled else { return false }
        let provider = effectiveProvider(configuration)
        if provider.isRemote { return provider.hasKey() }
        return !configuration.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Resolve the cleanup provider, applying the RAM-low fallback: a **local** cleanup switches
    /// to a configured cloud provider when free RAM drops below the threshold.
    static func effectiveProvider(_ configuration: WritingPolishConfiguration) -> CleanupProvider {
        var provider = configuration.cleanupProvider
        if provider == .ollama,
           SystemMemory.availableMemoryGB() < configuration.cleanupRAMThresholdGB,
           let cloud = CleanupModel.model(id: configuration.cleanupModelID)?.provider,
           cloud.isRemote, cloud.hasKey() {
            // The cloud model last picked is the one the request will name, so use its company.
            provider = cloud
        }
        return provider
    }

    /// Static help text for Settings / Onboarding (no network).
    static func configurationSummary(config: WritingPolishConfiguration) -> String {
        let provider = effectiveProvider(config)
        switch provider {
        case .openRouter, .openAI, .anthropic, .gemini:
            let model = CleanupModel.model(id: config.cleanupModelID)?.label ?? config.cleanupModelID
            if provider.hasKey() {
                return "Cleans up via \(provider.displayName) · \(model)."
            }
            return "Add a \(provider.displayName) API key below to enable cloud cleanup."
        case .ollama:
            let base = OllamaPolishClient.normalizeBaseURL(config.ollamaBaseURL)
            let model = config.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if model.isEmpty {
                return "Set an Ollama model name (e.g. llama3.2:3b)."
            }
            return "Uses local Ollama at \(base) with model “\(model)”."
        }
    }

    /// Best-effort cleanup; falls back to `rawTranscript` on failure.
    static func polish(rawTranscript: String, configuration: WritingPolishConfiguration) async -> String {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return rawTranscript }
        guard configuration.isEnabled else { return rawTranscript }

        guard !Task.isCancelled else { return rawTranscript }
        let provider = effectiveProvider(configuration)

        // Remote cleanup (OpenRouter / OpenAI) uses the shared transcription cleanup prompt.
        if provider.isRemote, !Task.isCancelled {
            do {
                let out = try await RemoteCleanupClient.cleanup(
                    provider: provider,
                    modelID: configuration.cleanupModelID,
                    transcript: trimmed
                )
                let clean = sanitizeModelOutput(out).trimmingCharacters(in: .whitespacesAndNewlines)
                if isPlausibleCleanup(raw: trimmed, cleaned: clean) { return clean }
                print("WritingPolishService: cleanup output looked like an answer, not a cleanup; keeping raw text")
                return rawTranscript
            } catch is CancellationError {
                return rawTranscript
            } catch {
                print("WritingPolishService: remote cleanup (\(provider.rawValue)) failed — \(error.localizedDescription); falling back")
                // fall through to local / raw
            }
        }

        // Cancellation of cloud cleanup must not start a second request via Ollama.
        guard !Task.isCancelled else { return rawTranscript }

        // Local Ollama path (existing behavior + presets).
        let model = configuration.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return rawTranscript }
        do {
            let system = buildSystemPrompt(configuration: configuration)
            let polished = try await OllamaPolishClient.polish(
                baseURLString: configuration.ollamaBaseURL,
                model: model,
                temperature: configuration.ollamaTemperature,
                systemPrompt: system,
                userTranscript: trimmed
            )
            let out = sanitizeModelOutput(polished).trimmingCharacters(in: .whitespacesAndNewlines)
            // Styles like Bullet list or Message reshape text on purpose; guard only Clean.
            guard !out.isEmpty else { return rawTranscript }
            if configuration.preset == .clean, !isPlausibleCleanup(raw: trimmed, cleaned: out) {
                return rawTranscript
            }
            return out
        } catch is CancellationError {
            return rawTranscript
        } catch {
            print("WritingPolishService: Ollama polish failed — \(error.localizedDescription)")
            return rawTranscript
        }
    }

    /// Safety net for the failure that hurts most: the model *answering* the dictation
    /// ("what's the capital of France" → "Paris") or writing an essay instead of cleaning it.
    /// A cleanup keeps roughly the same number of words; self-corrections and fillers can halve
    /// it, so the floor is loose. Outside the band we keep the raw transcript.
    static func isPlausibleCleanup(raw: String, cleaned: String) -> Bool {
        guard !cleaned.isEmpty, !cleaned.contains("<transcript>"), !cleaned.contains("</transcript>") else { return false }
        let rawWords = raw.split(whereSeparator: \.isWhitespace).count
        let cleanWords = cleaned.split(whereSeparator: \.isWhitespace).count
        if raw.hasSuffix("?"), !cleaned.hasSuffix("?") { return false }
        guard rawWords >= 4 else { return cleanWords * 2 >= rawWords && cleanWords <= rawWords + 4 }
        let ratio = Double(cleanWords) / Double(rawWords)
        return ratio >= 0.35 && cleanWords <= Int(Double(rawWords) * 1.6) + 6
    }

    // MARK: - Private

    /// Strip accidental code fences or wrapping quotes from model output.
    private static func sanitizeModelOutput(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "<transcript>", with: "")
            .replacingOccurrences(of: "</transcript>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            s = String(s.dropFirst(3))
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasSuffix("```") {
                s = String(s.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let quoted =
            (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'"))
        if quoted, s.count >= 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }
}
