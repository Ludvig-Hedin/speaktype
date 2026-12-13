import Foundation

/// Sends one recording to OpenRouter, the same route and model the Mac app uses with your
/// own key: `openai/gpt-transcribe`, hinted to Swedish and English.
struct Transcriber {
    enum Failure: Error, Equatable {
        case noKey, invalidKey, rateLimited, offline, server(Int), empty

        var message: String {
            switch self {
            case .noKey: return "Add your OpenRouter key in Hum."
            case .invalidKey: return "Your OpenRouter key was refused."
            case .rateLimited: return "Too many requests. Try again in a moment."
            case .offline: return "No internet connection."
            case .server: return "Transcription failed. Try again."
            case .empty: return "Didn't catch anything."
            }
        }
    }

    static let endpoint = URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
    static let model = "openai/gpt-transcribe"

    var key: String
    var languages: [String] = ["sv", "en"]
    var session: URLSession = .shared

    func request(audio: Data, format: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://github.com/Ludvig-Hedin/speaktype", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Hum for iPhone", forHTTPHeaderField: "X-Title")
        var body: [String: Any] = [
            "model": Self.model,
            "input_audio": ["data": audio.base64EncodedString(), "format": format],
        ]
        if !languages.isEmpty {
            // OpenRouter passes native options on to the provider that serves the model.
            body["provider"] = ["options": ["openai": ["languages": languages]]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Two quick retries for timeouts, 429 and 5xx; everything else fails at once.
    func transcribe(_ file: URL) async throws -> String {
        let audio = try Data(contentsOf: file)
        let request = try request(audio: audio, format: file.pathExtension.lowercased())
        var attempt = 0
        while true {
            do {
                return try await send(request)
            } catch let failure as Failure where attempt < 2 && failure.isTemporary {
                attempt += 1
                try await Task.sleep(for: .milliseconds(attempt == 1 ? 500 : 1500))
            }
        }
    }

    private func send(_ request: URLRequest) async throws -> String {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code)
                ? Failure.offline : Failure.server(error.errorCode)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200...299:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String else { throw Failure.server(status) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw Failure.empty }
            return trimmed
        case 401, 403: throw Failure.invalidKey
        case 429: throw Failure.rateLimited
        default: throw Failure.server(status)
        }
    }
}

extension Transcriber.Failure {
    var isTemporary: Bool {
        switch self {
        case .rateLimited: return true
        case .server(let code): return code >= 500 || code < 0
        default: return false
        }
    }
}
