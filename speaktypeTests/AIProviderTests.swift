import AppKit
import XCTest
@testable import speaktype

final class AIProviderTests: XCTestCase {

    // MARK: - One key per company

    func testOldKeychainNamesStillWork() {
        // Keys saved before the shared list must keep working after the update.
        XCTAssertEqual(AIProvider.openRouter.keychainAccount, "openrouter_api_key")
        XCTAssertEqual(AIProvider.openAI.keychainAccount, "openai_api_key")
        XCTAssertEqual(AIProvider.groq.keychainAccount, "groq_api_key")
        XCTAssertEqual(RemoteProvider.openAI.keychainAccount, CleanupProvider.openAI.keychainAccount)
        XCTAssertEqual(RemoteProvider.gemini.keychainAccount, CleanupProvider.gemini.keychainAccount)
    }

    func testWhatEachCompanyCanDo() {
        XCTAssertFalse(AIProvider.anthropic.canTranscribe, "Claude can't listen to audio")
        XCTAssertTrue(AIProvider.anthropic.canPolish)
        XCTAssertTrue(AIProvider.gemini.canTranscribe)
        XCTAssertNil(RemoteProvider(.anthropic))
        XCTAssertNil(CleanupProvider(.groq))
        for provider in AIProvider.allCases where provider.canTranscribe {
            XCTAssertFalse(RemoteTranscriptionModel.models(for: RemoteProvider(provider)!).isEmpty, "\(provider)")
        }
        for provider in AIProvider.allCases where provider.canPolish {
            XCTAssertFalse(CleanupModel.models(for: CleanupProvider(provider)!).isEmpty, "\(provider)")
        }
    }

    func testEveryModelHasALogoInTheAssetCatalog() {
        let logos = Set(RemoteTranscriptionModel.catalog.map(\.logoAsset) + CleanupModel.catalog.map(\.logoAsset)
            + AIProvider.allCases.map(\.logoAsset) + ["LogoOllama"])
        for logo in logos {
            XCTAssertNotNil(NSImage(named: logo), "Missing asset \(logo)")
        }
    }

    // MARK: - Key check requests

    func testKeyCheckUsesEachCompanysAuthHeader() throws {
        let anthropic = try XCTUnwrap(AIProviderKeyCheck.request(for: .anthropic, key: "k"))
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "x-api-key"), "k")
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "anthropic-version"), AnthropicAPI.version)
        XCTAssertNil(anthropic.value(forHTTPHeaderField: "Authorization"))

        let gemini = try XCTUnwrap(AIProviderKeyCheck.request(for: .gemini, key: "k"))
        XCTAssertEqual(gemini.value(forHTTPHeaderField: "x-goog-api-key"), "k")
        XCTAssertFalse(gemini.url!.absoluteString.contains("key="), "key must not be in the URL")

        for provider in [AIProvider.openAI, .openRouter, .groq] {
            let request = try XCTUnwrap(AIProviderKeyCheck.request(for: provider, key: "k"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        }
        // OpenRouter's model list is public, so the check must hit an endpoint that needs a key.
        XCTAssertEqual(AIProviderKeyCheck.request(for: .openRouter, key: "k")?.url?.path, "/api/v1/key")
    }

    // MARK: - Polish requests

    func testAnthropicPolishUsesMessagesAPIWithoutThinking() throws {
        let body = RemoteCleanupClient.requestBody(
            provider: .anthropic, modelID: "claude-haiku-5-5", transcript: "hej hej",
            instruction: "clean", wrapInTags: true)
        XCTAssertEqual(body["system"] as? String, "clean")
        XCTAssertEqual(body["thinking"] as? [String: String], ["type": "disabled"])
        XCTAssertNil(body["temperature"], "API version 2026-10-21 rejects sampling controls")
        XCTAssertGreaterThanOrEqual(body["max_tokens"] as? Int ?? 0, 1024)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"], "user")

        let sonnet = RemoteCleanupClient.requestBody(
            provider: .anthropic, modelID: "claude-sonnet-5-5", transcript: "hej",
            instruction: "clean", wrapInTags: true)
        XCTAssertEqual(sonnet["thinking"] as? [String: String], ["type": "between_tools"],
                       "Sonnet 5.5 rejects disabled thinking")
        XCTAssertEqual(CleanupProvider.anthropic.chatCompletionsURL, AnthropicAPI.messagesURL)
    }

    func testGeminiAndOpenAIPolishUseChatCompletions() {
        XCTAssertEqual(CleanupProvider.gemini.chatCompletionsURL?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        let openAI = RemoteCleanupClient.requestBody(
            provider: .openAI, modelID: "gpt-6-luna", transcript: "hej", instruction: "clean", wrapInTags: true)
        XCTAssertNil(openAI["temperature"], "GPT reasoning models only take the default temperature")
        XCTAssertNil(openAI["provider"], "OpenRouter-only field")
        XCTAssertEqual((openAI["messages"] as? [[String: String]])?.first?["role"], "system")
    }

    func testChosenModelDecidesThePolishCompany() {
        let suite = "AIProviderTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CleanupProvider.openRouter.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
        defaults.set("claude-haiku-5-5", forKey: WritingPolishUserDefaults.cleanupModelKey)
        XCTAssertEqual(WritingPolishConfiguration.loadFromUserDefaults(defaults).cleanupProvider, .anthropic)

        // Local polish stays local even with a cloud model remembered.
        defaults.set(CleanupProvider.ollama.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
        XCTAssertEqual(WritingPolishConfiguration.loadFromUserDefaults(defaults).cleanupProvider, .ollama)
    }

    func testRetiredModelMigrationKeepsDirectPicks() {
        let suite = "AIProviderTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("gemini-3.8-flash", forKey: WritingPolishUserDefaults.cleanupModelKey)
        CleanupModel.migrateRetiredSelection(defaults)
        XCTAssertEqual(defaults.string(forKey: WritingPolishUserDefaults.cleanupModelKey), "gemini-3.8-flash")
    }

    // MARK: - Gemini speech to text

    func testGeminiTranscriptionRequest() throws {
        let model = try XCTUnwrap(RemoteTranscriptionModel.models(for: .gemini).first)
        let client = RemoteTranscriptionClient(provider: .gemini, model: model)
        let request = try client.makeRequest(
            key: "k", audioData: Data([1, 2, 3]), filename: "clip.wav",
            language: DictationHints.swedishEnglish, dictionary: "Hum\nOpenRouter")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/\(model.id):generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "k")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        let parts = try XCTUnwrap(((json["contents"] as? [[String: Any]])?.first?["parts"]) as? [[String: Any]])
        let instruction = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(instruction.contains("Never translate"))
        XCTAssertTrue(instruction.contains("Swedish and English"))
        XCTAssertTrue(instruction.contains("OpenRouter"))
        let audio = try XCTUnwrap(parts.last?["inline_data"] as? [String: String])
        XCTAssertEqual(audio["mime_type"], "audio/wav")
        XCTAssertEqual(audio["data"], Data([1, 2, 3]).base64EncodedString())
    }

    func testMaskedKeyNeverShowsTheMiddle() {
        let key = "sk-or-v1-abcdefghijklmnopqrstuvwxyz0123456789"
        let masked = APIKeyRow.mask(key)
        XCTAssertTrue(masked.hasPrefix("sk-or-v1"))
        XCTAssertTrue(masked.hasSuffix("6789"))
        XCTAssertFalse(masked.contains("mnop"))
        XCTAssertEqual(APIKeyRow.mask("short"), "••••••••")
    }
}
