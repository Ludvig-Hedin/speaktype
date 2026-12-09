import Foundation

/// Where the LLM cleanup step runs. OpenRouter, OpenAI and Gemini speak OpenAI-compatible
/// `/chat/completions`; Anthropic uses its own Messages API. Keys come from `AIProvider`.
nonisolated enum CleanupProvider: String, CaseIterable, Codable, Identifiable {
    case openRouter   // default remote
    case openAI
    case anthropic
    case gemini
    case ollama       // local (existing behavior)
    case humCloud     // Hum's relay (`/v1/polish`), included with Pro, no key

    var id: String { rawValue }

    var aiProvider: AIProvider? {
        switch self {
        case .openRouter: return .openRouter
        case .openAI: return .openAI
        case .anthropic: return .anthropic
        case .gemini: return .gemini
        case .ollama, .humCloud: return nil
        }
    }

    var displayName: String {
        if self == .humCloud { return "Hum Cloud" }
        return aiProvider?.shortName ?? "Local (Ollama)"
    }

    var isRemote: Bool { self != .ollama }

    /// Base URL including the version path (no trailing slash). `nil` for local and Anthropic.
    var baseURL: String? {
        switch self {
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .gemini: return GeminiAPI.base + "/openai"
        case .anthropic, .ollama, .humCloud: return nil
        }
    }

    var chatCompletionsURL: URL? {
        if self == .anthropic { return AnthropicAPI.messagesURL }
        if self == .humCloud { return HumBackend.endpoint("/v1/polish") }
        guard let baseURL else { return nil }
        return URL(string: baseURL + "/chat/completions")
    }

    var modelsListURL: URL? {
        guard let baseURL else { return nil }
        return URL(string: baseURL + "/models")
    }

    /// Keychain account for the key, shared with speech to text where the company does both.
    var keychainAccount: String { aiProvider?.keychainAccount ?? "" }

    /// Env var checked before the Keychain.
    var envVar: String? { aiProvider?.envVar }

    var apiKeyURL: String? { aiProvider?.apiKeyURL.absoluteString }

    func hasKey() -> Bool {
        if self == .humCloud { return HumCloudAccess.isUsable() }
        guard let aiProvider else { return true }
        return aiProvider.hasKey
    }

    init?(_ provider: AIProvider) {
        switch provider {
        case .openRouter: self = .openRouter
        case .openAI: self = .openAI
        case .anthropic: self = .anthropic
        case .gemini: self = .gemini
        case .groq: return nil
        }
    }
}
