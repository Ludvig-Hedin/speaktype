import Foundation

/// One AI company the user can connect with their own API key. A key is entered once and is
/// then used for every job that company can do: speech to text, writing polish, or both.
///
/// Keychain account names match the older per-feature names (`openrouter_api_key`,
/// `openai_api_key`, `groq_api_key`), so keys saved before this list existed keep working.
nonisolated enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case openAI
    case anthropic
    case gemini
    case openRouter
    case groq

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        }
    }

    /// Short name used inside sentences and badges.
    var shortName: String {
        switch self {
        case .gemini: return "Gemini"
        default: return displayName
        }
    }

    /// What people know the company for.
    var tagline: String {
        switch self {
        case .openAI: return "ChatGPT and GPT Transcribe"
        case .anthropic: return "Claude"
        case .gemini: return "Gemini Flash"
        case .openRouter: return "Many companies, one key"
        case .groq: return "Very fast Whisper"
        }
    }

    var logoAsset: String {
        switch self {
        case .openAI: return "LogoOpenAI"
        case .anthropic: return "LogoClaude"
        case .gemini: return "LogoGemini"
        case .openRouter: return "LogoOpenRouter"
        case .groq: return "LogoGroq"
        }
    }

    var keychainAccount: String {
        switch self {
        case .openAI: return "openai_api_key"
        case .anthropic: return "anthropic_api_key"
        case .gemini: return "gemini_api_key"
        case .openRouter: return "openrouter_api_key"
        case .groq: return "groq_api_key"
        }
    }

    /// Env var checked before the Keychain (dev convenience when launched from a shell).
    var envVar: String {
        switch self {
        case .openAI: return "OPENAI_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .gemini: return "GEMINI_API_KEY"
        case .openRouter: return "OPENROUTER_API_KEY"
        case .groq: return "GROQ_API_KEY"
        }
    }

    var apiKeyURL: URL {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")!
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")!
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .openRouter: return URL(string: "https://openrouter.ai/keys")!
        case .groq: return URL(string: "https://console.groq.com/keys")!
        }
    }

    /// How keys from this company usually start; used as the field placeholder.
    var keyPlaceholder: String {
        switch self {
        case .openAI: return "sk-proj-…"
        case .anthropic: return "sk-ant-…"
        case .gemini: return "AIza…"
        case .openRouter: return "sk-or-…"
        case .groq: return "gsk_…"
        }
    }

    /// Claude can't listen to audio, so Anthropic is polish only.
    var canTranscribe: Bool { self != .anthropic }
    /// Groq is kept for its fast Whisper; its chat models aren't in the polish list.
    var canPolish: Bool { self != .groq }

    var usageLabel: String {
        switch (canTranscribe, canPolish) {
        case (true, true): return "Speech to text and polish"
        case (true, false): return "Speech to text"
        default: return "Polish"
        }
    }

    var hasKey: Bool {
        RemoteAPIKeyStore.hasKey(account: keychainAccount, envVar: envVar)
    }

    /// Order in the API keys list: the three big names first, then the routers.
    static let displayOrder: [AIProvider] = [.openAI, .anthropic, .gemini, .openRouter, .groq]
}

// MARK: - Key check

/// Checks a pasted key with one cheap read-only call (the company's model list), so the user
/// learns right away whether it works. The key is only used for that request.
nonisolated enum AIProviderKeyCheck {
    enum Outcome: Equatable {
        case valid
        case rejected
        /// Couldn't reach the company; the key is saved anyway.
        case unreachable
    }

    static func check(_ provider: AIProvider, key: String) async -> Outcome {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let request = request(for: provider, key: trimmed) else { return .rejected }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unreachable }
            switch http.statusCode {
            case 200...299: return .valid
            case 400, 401, 403: return .rejected
            default: return .unreachable
            }
        } catch {
            return .unreachable
        }
    }

    static func request(for provider: AIProvider, key: String) -> URLRequest? {
        let urlString: String
        switch provider {
        case .openAI: urlString = "https://api.openai.com/v1/models"
        case .anthropic: urlString = "https://api.anthropic.com/v1/models?limit=1"
        case .gemini: urlString = "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1"
        // /models is public on OpenRouter; /key needs a valid key.
        case .openRouter: urlString = "https://openrouter.ai/api/v1/key"
        case .groq: urlString = "https://api.groq.com/openai/v1/models"
        }
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        switch provider {
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(AnthropicAPI.version, forHTTPHeaderField: "anthropic-version")
        case .gemini:
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        default:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

nonisolated enum AnthropicAPI {
    static let version = "2026-10-21"
    static let messagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
}

nonisolated enum GeminiAPI {
    static let base = "https://generativelanguage.googleapis.com/v1beta"
    /// Google's OpenAI-compatible chat endpoint (used for writing polish).
    static let chatCompletionsURL = URL(string: base + "/openai/chat/completions")!

    static func generateContentURL(model: String) -> URL? {
        URL(string: base + "/models/\(model):generateContent")
    }
}

// MARK: - Ratings shown next to every model

/// The two numbers people compare models by, on a 1–5 scale. Cloud ratings come from our
/// dictation benchmark (2026-11-23) where a model was tested, and from the company's own
/// positioning otherwise; they're a guide, not a measurement.
nonisolated struct ModelRating: Hashable {
    let quality: Int
    let speed: Int
}
