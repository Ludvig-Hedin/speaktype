import Foundation

/// A cloud transcription provider. OpenAI, OpenRouter and Groq expose an OpenAI-compatible
/// `/v1/audio/transcriptions` endpoint; Gemini is called through its own `generateContent`.
/// Hum Cloud is Hum's own relay: no key, the device token from the Hum account instead.
/// Keys, links and names for the others come from the shared `AIProvider` list.
enum RemoteProvider: String, CaseIterable, Codable, Identifiable {
    case humCloud
    case openRouter
    case openAI
    case groq
    case gemini

    var id: String { rawValue }

    /// The company behind a key. `nil` for Hum Cloud, which needs no key.
    var aiProvider: AIProvider? {
        switch self {
        case .humCloud: return nil
        case .openRouter: return .openRouter
        case .openAI: return .openAI
        case .groq: return .groq
        case .gemini: return .gemini
        }
    }

    init?(_ provider: AIProvider) {
        switch provider {
        case .openRouter: self = .openRouter
        case .openAI: self = .openAI
        case .groq: self = .groq
        case .gemini: self = .gemini
        case .anthropic: return nil
        }
    }

    var displayName: String { aiProvider?.shortName ?? "Hum Cloud" }

    /// Base URL (no trailing slash). Groq's OpenAI-compatible surface lives under `/openai`.
    var baseURLString: String {
        switch self {
        case .humCloud: return HumBackend.apiBase.absoluteString
        case .openRouter: return "https://openrouter.ai/api"
        case .openAI: return "https://api.openai.com"
        case .groq: return "https://api.groq.com/openai"
        case .gemini: return GeminiAPI.base
        }
    }

    var transcriptionPath: String { self == .humCloud ? "/v1/transcribe" : "/v1/audio/transcriptions" }

    var transcriptionURL: URL? { URL(string: baseURLString + transcriptionPath) }

    /// Keychain account name for this provider's API key (see `RemoteAPIKeyStore`).
    /// Hum Cloud has none: its device token lives in `HumDeviceTokenStore`.
    var keychainAccount: String { aiProvider?.keychainAccount ?? "" }

    /// Env var checked before the Keychain (dev convenience). Never used for Hum Cloud.
    var envVar: String? { aiProvider?.envVar }

    var providerKind: TranscriptionProviderKind {
        switch self {
        case .humCloud: return .humCloud
        case .openRouter: return .openRouter
        case .openAI: return .openAI
        case .groq: return .groq
        case .gemini: return .gemini
        }
    }

    /// Where the user creates an API key — shown as a help link in settings.
    var apiKeyURL: String? { aiProvider?.apiKeyURL.absoluteString }

    /// Hum Cloud sends the same request body as OpenRouter (the relay forwards it there).
    var requestFormat: RemoteProvider { self == .humCloud ? .openRouter : self }
}

/// A remote transcription model + its pricing, used for the picker and cost estimation.
///
/// NOTE: prices are **estimates** as of 2026 and change — verify against each provider's
/// pricing page. They are only used to show an approximate running cost in Statistics.
struct RemoteTranscriptionModel: Identifiable, Equatable, Hashable {
    let id: String            // API model id sent to the provider
    let provider: RemoteProvider
    let name: String          // human label
    let note: String          // short descriptor for the picker
    let pricePerMinuteUSD: Double?
    var rating = ModelRating(quality: 3, speed: 3)
    /// Logo of the company that made the model (may differ from the provider serving it).
    var makerLogo: String? = nil

    var logoAsset: String { makerLogo ?? provider.aiProvider?.logoAsset ?? "AppLogo" }

    /// The model id the request names. Hum Cloud runs GPT Transcribe through OpenRouter.
    var apiModelID: String { provider == .humCloud ? Self.humCloudAPIModelID : id }

    var supportsDictationHints: Bool {
        apiModelID == "openai/gpt-transcribe" || apiModelID == "gpt-transcribe"
    }

    static let humCloudID = "hum-cloud"
    static let humCloudAPIModelID = "openai/gpt-transcribe"

    /// Estimated USD cost for a clip of the given length.
    func costEstimate(durationSeconds: TimeInterval) -> Double? {
        guard let price = pricePerMinuteUSD, durationSeconds > 0 else { return nil }
        return (durationSeconds / 60.0) * price
    }

    static let catalog: [RemoteTranscriptionModel] = [
        // Hum Cloud: GPT Transcribe through Hum's relay, included with Pro (no per-use price).
        RemoteTranscriptionModel(
            id: humCloudID, provider: .humCloud,
            name: "Hum Cloud", note: "No key needed. Audio goes to OpenAI to be transcribed. Hum keeps nothing.",
            pricePerMinuteUSD: nil, rating: .init(quality: 5, speed: 4), makerLogo: "AppLogo"
        ),
        // OpenRouter. The same key is used by the writing-polish client.
        // Benchmarked 2026-11-23 on 17 real dictations (Swedish, English, mixed). GPT Transcribe
        // was the only one that never translated or dropped a Swedish/English switch.
        RemoteTranscriptionModel(
            id: "openai/gpt-transcribe", provider: .openRouter,
            name: "GPT Transcribe", note: "Best with mixed Swedish and English",
            pricePerMinuteUSD: 0.0045, rating: .init(quality: 5, speed: 4), makerLogo: "LogoOpenAI"
        ),
        RemoteTranscriptionModel(
            id: "assemblyai/universal-3-6-pro", provider: .openRouter,
            name: "AssemblyAI Universal-3.6 Pro", note: "Fastest, sometimes misses language switches",
            pricePerMinuteUSD: 0.005, rating: .init(quality: 4, speed: 5), makerLogo: "LogoAssemblyAI"
        ),
        RemoteTranscriptionModel(
            id: "elevenlabs/scribe-v2", provider: .openRouter,
            name: "ElevenLabs Scribe v2", note: "Very accurate, slower on long clips",
            pricePerMinuteUSD: 0.0037, rating: .init(quality: 5, speed: 3), makerLogo: "LogoElevenLabs"
        ),
        RemoteTranscriptionModel(
            id: "mistralai/voxtral-mini-transcribe-3-0", provider: .openRouter,
            name: "Voxtral Mini Transcribe 3", note: "Cheap, best when you stick to one language",
            pricePerMinuteUSD: 0.0035, rating: .init(quality: 4, speed: 4), makerLogo: "LogoMistral"
        ),
        // OpenAI — https://openai.com/api/pricing
        RemoteTranscriptionModel(
            id: "gpt-transcribe", provider: .openAI,
            name: "GPT Transcribe", note: "Names and mixed languages",
            pricePerMinuteUSD: 0.0045, rating: .init(quality: 5, speed: 4)
        ),
        RemoteTranscriptionModel(
            id: "gpt-4o-mini-transcribe", provider: .openAI,
            name: "GPT-4o mini Transcribe", note: "Fast and cheap",
            pricePerMinuteUSD: 0.003, rating: .init(quality: 3, speed: 5)
        ),
        RemoteTranscriptionModel(
            id: "gpt-4o-transcribe", provider: .openAI,
            name: "GPT-4o Transcribe", note: "Accurate, older generation",
            pricePerMinuteUSD: 0.006, rating: .init(quality: 4, speed: 4)
        ),
        RemoteTranscriptionModel(
            id: "whisper-1", provider: .openAI,
            name: "Whisper v2", note: "The classic",
            pricePerMinuteUSD: 0.006, rating: .init(quality: 3, speed: 3)
        ),
        // Gemini — audio is billed as input tokens (~32 per second) plus the text it writes.
        RemoteTranscriptionModel(
            id: "gemini-3.5-flash-lite", provider: .gemini,
            name: "Gemini 3.5 Flash Lite", note: "Cheapest cloud option",
            pricePerMinuteUSD: 0.001, rating: .init(quality: 3, speed: 4)
        ),
        RemoteTranscriptionModel(
            id: "gemini-3.8-flash", provider: .gemini,
            name: "Gemini 3.8 Flash", note: "Smarter with names and punctuation",
            pricePerMinuteUSD: 0.0022, rating: .init(quality: 4, speed: 4)
        ),
        // Groq — https://groq.com/pricing (billed per audio-hour, normalized to per-minute here)
        RemoteTranscriptionModel(
            id: "whisper-large-v3-turbo", provider: .groq,
            name: "Whisper Large v3 Turbo", note: "Near instant, very cheap",
            pricePerMinuteUSD: 0.000667, rating: .init(quality: 3, speed: 5), makerLogo: "LogoOpenAI"
        ),
        RemoteTranscriptionModel(
            id: "whisper-large-v3", provider: .groq,
            name: "Whisper Large v3", note: "Most accurate Whisper",
            pricePerMinuteUSD: 0.00185, rating: .init(quality: 4, speed: 5), makerLogo: "LogoOpenAI"
        ),
    ]

    static func models(for provider: RemoteProvider) -> [RemoteTranscriptionModel] {
        catalog.filter { $0.provider == provider }
    }

    static func model(id: String) -> RemoteTranscriptionModel? {
        catalog.first { $0.id == id }
    }

    /// First model for a provider — the default when the user picks a provider with no model set.
    static func defaultModel(for provider: RemoteProvider) -> RemoteTranscriptionModel? {
        models(for: provider).first
    }
}
