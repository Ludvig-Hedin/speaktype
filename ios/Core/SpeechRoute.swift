import Foundation

/// Where speech is written down.
enum SpeechRoute: String, Codable, CaseIterable {
    /// Hum's own cloud, through a signed-in Hum account with Pro.
    case humCloud
    /// The user's own key at OpenRouter, OpenAI or Groq.
    case ownKey
    /// Whisper on this iPhone. Free and private; nothing leaves the phone.
    case onDevice
}

/// A company the user can bring their own key for, with the model Hum uses there.
enum CloudProvider: String, Codable, CaseIterable, Identifiable {
    case openRouter, openAI, groq

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .groq: return "Groq"
        }
    }

    /// The best model for Swedish and English at each company (same as the Mac's first choice).
    var transcriptionModel: String {
        switch self {
        case .openRouter: return "openai/gpt-transcribe"
        case .openAI: return "gpt-transcribe"
        case .groq: return "whisper-large-v3-turbo"
        }
    }

    var transcriptionURL: URL {
        switch self {
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
        case .openAI: return URL(string: "https://api.openai.com/v1/audio/transcriptions")!
        case .groq: return URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
        }
    }

    /// Chat endpoint for polish and summaries. Groq keys write summaries with an open model.
    var chatURL: URL {
        switch self {
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        case .openAI: return URL(string: "https://api.openai.com/v1/chat/completions")!
        case .groq: return URL(string: "https://api.groq.com/openai/v1/chat/completions")!
        }
    }

    var chatModel: String {
        switch self {
        case .openRouter: return "anthropic/claude-haiku-5.5"
        case .openAI: return "gpt-6-luna"
        case .groq: return "openai/gpt-oss-120b"
        }
    }

    /// How a pasted key starts, so Hum can tell which company it belongs to.
    static func provider(forKey key: String) -> CloudProvider? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count > 20, !key.contains(where: \.isWhitespace) else { return nil }
        if key.hasPrefix("sk-or-") { return .openRouter }
        if key.hasPrefix("gsk_") { return .groq }
        if key.hasPrefix("sk-") { return .openAI }
        return nil
    }
}

/// What can be used right now, read fresh before each recording is written down.
struct RouteAvailability: Equatable {
    var hasHumCloud = false
    /// Providers that have a saved key, in the order the user prefers.
    var keyedProviders: [CloudProvider] = []
    var localModelReady = false
}

enum RoutePicker {
    /// The chosen route when it can work, otherwise the first one that can (cloud before
    /// local, because a local model may not be downloaded yet). Nil when nothing is set up.
    static func pick(_ preferred: SpeechRoute, _ available: RouteAvailability) -> SpeechRoute? {
        func works(_ route: SpeechRoute) -> Bool {
            switch route {
            case .humCloud: return available.hasHumCloud
            case .ownKey: return !available.keyedProviders.isEmpty
            case .onDevice: return available.localModelReady
            }
        }
        if works(preferred) { return preferred }
        // "On this iPhone" never falls back to a cloud route: the voice must stay on the phone.
        if preferred == .onDevice { return nil }
        return [SpeechRoute.humCloud, .ownKey, .onDevice].first(where: works)
    }

    /// The key to use: the preferred company if it has a key, else the first that does.
    static func provider(_ preferred: CloudProvider, _ available: RouteAvailability) -> CloudProvider? {
        available.keyedProviders.contains(preferred) ? preferred : available.keyedProviders.first
    }
}

/// Builds the HTTP request for one audio file. Pure, so tests can check every route.
enum TranscriptionRequest {
    /// `languages` empty means auto-detect. `keywords` are dictionary words to spell your way.
    static func make(provider: CloudProvider, url: URL? = nil, bearer: String, audio: Data, format: String,
                     languages: [String], keywords: [String]) throws -> URLRequest {
        var request = URLRequest(url: url ?? provider.transcriptionURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        let format = format.lowercased()

        if provider == .openRouter, jsonFormats.contains(format) {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("https://github.com/Ludvig-Hedin/speaktype", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Hum for iPhone", forHTTPHeaderField: "X-Title")
            var body: [String: Any] = [
                "model": provider.transcriptionModel,
                "input_audio": ["data": audio.base64EncodedString(), "format": format],
            ]
            var options: [String: [String]] = [:]
            if !languages.isEmpty { options["languages"] = languages }
            if !keywords.isEmpty { options["keywords"] = keywords }
            if !options.isEmpty { body["provider"] = ["options": ["openai": options]] }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return request
        }

        var fields = [("model", provider.transcriptionModel), ("response_format", "json")]
        switch provider {
        case .openAI:
            fields += languages.map { ("languages[]", $0) }
            fields += keywords.map { ("keywords[]", $0) }
        default:
            if languages.count == 1 { fields.append(("language", languages[0])) }
            var context: [String] = []
            if languages.count > 1 { context.append("The audio may mix \(languages.map(languageName).joined(separator: " and ")).") }
            if !keywords.isEmpty { context.append("Possible terms: \(keywords.joined(separator: ", ")).") }
            if !context.isEmpty { fields.append(("prompt", context.joined(separator: " "))) }
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipart(boundary: boundary, audio: audio, filename: "audio.\(format)", fields: fields)
        return request
    }

    static let jsonFormats: Set<String> = ["wav", "mp3", "flac", "m4a", "ogg", "webm", "aac"]

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    static func multipart(boundary: String, audio: Data, filename: String, fields: [(String, String)]) -> Data {
        var body = Data()
        func add(_ string: String) { body.append(Data(string.utf8)) }
        for (name, value) in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        add("Content-Type: application/octet-stream\r\n\r\n")
        body.append(audio)
        add("\r\n--\(boundary)--\r\n")
        return body
    }

    /// The text from a provider's JSON answer, or nil when there is none.
    static func text(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Dictionary words as the Mac stores them (one per line), cleaned the same way.
enum DictationHints {
    static let maximumTerms = 30
    static let maximumTermBytes = 64

    static func keywords(in text: String) -> [String] {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "<>"))
        var seen: Set<String> = []
        var terms: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let term = line.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty, term.utf8.count <= maximumTermBytes,
                  term.rangeOfCharacter(from: forbidden) == nil,
                  seen.insert(term.precomposedStringWithCanonicalMapping.lowercased()).inserted else { continue }
            terms.append(term)
            if terms.count == maximumTerms { break }
        }
        return terms
    }

    /// "sv,en" → ["sv", "en"]; "" means auto-detect.
    static func languages(_ stored: String) -> [String] {
        if stored == "sv-en" { return ["sv", "en"] }
        var seen: Set<String> = []
        return stored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && $0 != "auto" && seen.insert($0).inserted }
    }
}
