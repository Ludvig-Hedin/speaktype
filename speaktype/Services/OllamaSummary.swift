import Foundation

/// Meeting summaries with a local Ollama model. Ollama's default context (2–4k tokens)
/// silently drops most of a long transcript, so each request sets `num_ctx` to fit, capped at
/// `maxContext`. A transcript larger than the cap is summarized in parts, then merged.
nonisolated enum OllamaSummary {
    /// A big context needs a lot of memory on top of the model, so smaller Macs ask for less.
    static let maxContext: Int = {
        let gb = SystemMemory.totalMemoryGB
        if gb >= 32 { return 32_768 }
        if gb >= 16 { return 16_384 }
        return 8_192
    }()
    static let minContext = 4_096
    /// Room for the instruction and the answer.
    static let reservedTokens = 2_048
    /// Conservative: about 3 UTF-8 bytes per token (å, ä, ö count as two bytes).
    static let bytesPerToken = 3

    static let mergeInstruction = """
        These are summaries of consecutive parts of one meeting, in order. Merge them into one \
        summary in the same language. Keep names, decisions, dates, and action items. Return only \
        the summary. Do not add facts that are not present in the parts.
        """

    static func estimatedTokens(_ text: String) -> Int {
        text.utf8.count / bytesPerToken + 1
    }

    /// Context for one request: the text plus reserve, rounded up to 1024, within the limits.
    static func contextSize(for text: String) -> Int {
        let needed = estimatedTokens(text) + reservedTokens
        let rounded = (needed + 1_023) / 1_024 * 1_024
        return min(maxContext, max(minContext, rounded))
    }

    static var maxPartBytes: Int { (maxContext - reservedTokens) * bytesPerToken }

    /// Splits on line breaks, then on spaces for an overlong line, so each part fits.
    static func parts(_ text: String, maxBytes: Int = maxPartBytes) -> [String] {
        guard text.utf8.count > maxBytes else { return [text] }
        var parts: [String] = []
        var current = ""
        func add(_ piece: String, separator: String) {
            let candidate = current.isEmpty ? piece : current + separator + piece
            if candidate.utf8.count <= maxBytes {
                current = candidate
            } else {
                if !current.isEmpty { parts.append(current) }
                current = piece
            }
        }
        for line in text.components(separatedBy: .newlines) where !line.isEmpty {
            if line.utf8.count <= maxBytes {
                add(line, separator: "\n")
            } else {
                for word in line.split(separator: " ") {
                    // A single "word" longer than a part (no spaces at all) is cut by characters.
                    var rest = Substring(word)
                    while rest.utf8.count > maxBytes {
                        var cut = rest.startIndex
                        var bytes = 0
                        while cut < rest.endIndex, bytes + rest[cut].utf8.count <= maxBytes {
                            bytes += rest[cut].utf8.count
                            cut = rest.index(after: cut)
                        }
                        add(String(rest[..<cut]), separator: " ")
                        rest = rest[cut...]
                    }
                    if !rest.isEmpty { add(String(rest), separator: " ") }
                }
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func summarize(_ transcript: String, configuration: WritingPolishConfiguration, model: String) async throws -> String {
        func ask(_ text: String, _ instruction: String) async throws -> String {
            try Task.checkCancellation()
            return try await OllamaPolishClient.polish(
                baseURLString: configuration.ollamaBaseURL,
                model: model,
                temperature: configuration.ollamaTemperature,
                systemPrompt: instruction,
                userTranscript: text,
                timeout: 300,
                contextTokens: contextSize(for: text + instruction)
            )
        }
        var text = transcript
        var instruction = RemoteCleanupClient.summaryInstruction
        // Each round shrinks the text a lot; it ends once it fits in one request. A model that
        // does not shorten its input still stops after three rounds.
        var round = 0
        while true {
            let pieces = parts(text)
            if pieces.count == 1 { return try await ask(text, instruction) }
            // Last round: merge every piece's summary in order rather than dropping any.
            if round == 3 {
                var merged: [String] = []
                for piece in pieces { merged.append(try await ask(piece, instruction)) }
                return merged.joined(separator: "\n\n")
            }
            round += 1
            var partials: [String] = []
            for piece in pieces {
                partials.append(try await ask(piece, RemoteCleanupClient.summaryInstruction))
            }
            text = partials.enumerated()
                .map { "Part \($0.offset + 1):\n\($0.element)" }
                .joined(separator: "\n\n")
            instruction = mergeInstruction
        }
    }
}
