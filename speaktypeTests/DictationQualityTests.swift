import Foundation
import XCTest
@testable import speaktype

final class DictationQualityTests: XCTestCase {
    func testDictionaryBoundsAndNormalizesHintsWithoutChangingPreferredSpelling() {
        let dictionary = " Clerk \nclerk\r\nGöteborg\nConvex Webhooks\n<invalid>\n\t\n"
            + String(repeating: "x", count: 200)
        XCTAssertEqual(DictationHints.keywords(in: dictionary), ["Clerk", "Göteborg", "Convex Webhooks"])
    }

    func testOpenRouterGPTTranscribeSendsNativeBilingualAndDictionaryHints() throws {
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .openRouter))
        let client = RemoteTranscriptionClient(provider: .openRouter, model: model)
        let request = try client.makeRequest(
            key: "test", audioData: Data([1, 2, 3]), filename: "test.wav",
            language: DictationHints.swedishEnglish, dictionary: "Clerk\nGöteborg"
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        )
        let provider = try XCTUnwrap(payload["provider"] as? [String: Any])
        let options = try XCTUnwrap(provider["options"] as? [String: [String: [String]]])
        XCTAssertEqual(options["openai"]?["languages"], ["sv", "en"])
        XCTAssertEqual(options["openai"]?["keywords"], ["Clerk", "Göteborg"])
        XCTAssertNil(payload["language"])
    }

    func testDirectGPTTranscribeUsesRepeatedMultipartFields() throws {
        let model = try XCTUnwrap(RemoteTranscriptionModel.model(id: "gpt-transcribe"))
        let client = RemoteTranscriptionClient(provider: .openAI, model: model)
        let request = try client.makeRequest(
            key: "test", audioData: Data(), filename: "test.wav",
            language: DictationHints.swedishEnglish, dictionary: "Clerk"
        )
        let body = try XCTUnwrap(request.httpBody.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(body.contains("name=\"languages[]\"\r\n\r\nsv"))
        XCTAssertTrue(body.contains("name=\"languages[]\"\r\n\r\nen"))
        XCTAssertTrue(body.contains("name=\"keywords[]\"\r\n\r\nClerk"))
        XCTAssertFalse(body.contains("name=\"language\""))
    }

    func testOtherProviderKeepsAutoDetectForMixedSpeechAndUsesSingleLanguageAsBefore() throws {
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .groq))
        let client = RemoteTranscriptionClient(provider: .groq, model: model)
        for language in [DictationHints.swedishEnglish, "sv"] {
            let request = try client.makeRequest(
                key: "test", audioData: Data(), filename: "test.wav",
                language: language, dictionary: "Clerk"
            )
            let body = try XCTUnwrap(request.httpBody.map { String(decoding: $0, as: UTF8.self) })
            XCTAssertEqual(body.contains("name=\"language\"\r\n\r\nsv"), language == "sv")
            XCTAssertFalse(body.contains("Clerk"))
        }
    }

    // MARK: - Several spoken languages

    func testLanguageListReadsNewAndOldValues() {
        XCTAssertEqual(DictationHints.languages(for: "auto"), [])
        XCTAssertEqual(DictationHints.languages(for: ""), [])
        XCTAssertEqual(DictationHints.languages(for: "sv"), ["sv"])
        XCTAssertEqual(DictationHints.languages(for: "sv,en,de,sv"), ["sv", "en", "de"])
        XCTAssertEqual(DictationHints.languages(for: DictationHints.swedishEnglish), ["sv", "en"])
        XCTAssertEqual(DictationHints.selection(for: []), "auto")
        XCTAssertEqual(DictationHints.selection(for: ["sv", "en"]), "sv,en")
        XCTAssertEqual(DictationHints.singleLanguage("sv"), "sv")
        XCTAssertNil(DictationHints.singleLanguage("sv,en"))
        XCTAssertNil(DictationHints.singleLanguage("auto"))
    }

    func testOldSwedishEnglishValueMovesToTheList() throws {
        let suite = "DictationQualityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(DictationHints.swedishEnglish, forKey: DictationHints.languageKey)
        DictationHints.migrateStoredLanguage(in: defaults)
        XCTAssertEqual(defaults.string(forKey: DictationHints.languageKey), "sv,en")
        defaults.set("de", forKey: DictationHints.languageKey)
        DictationHints.migrateStoredLanguage(in: defaults)
        XCTAssertEqual(defaults.string(forKey: DictationHints.languageKey), "de")
    }

    func testOnDeviceDetectionStaysInsidePickedLanguages() {
        let picked = "sv,en"
        XCTAssertEqual(DictationHints.constrain(detected: "en", to: picked), "en")
        XCTAssertEqual(DictationHints.constrain(detected: "sv", to: picked), "sv")
        // Norwegian or Danish heard while Swedish is picked: Swedish was meant.
        XCTAssertEqual(DictationHints.constrain(detected: "no", to: picked), "sv")
        XCTAssertEqual(DictationHints.constrain(detected: "da", to: picked), "sv")
        // Something unrelated: leave it to auto-detect instead of forcing a wrong language.
        XCTAssertNil(DictationHints.constrain(detected: "ja", to: picked))
        XCTAssertNil(DictationHints.constrain(detected: nil, to: picked))
        XCTAssertEqual(DictationHints.constrain(detected: "en", to: "de"), "de")
        XCTAssertNil(DictationHints.constrain(detected: "en", to: "auto"))
    }

    func testThreeLanguagesReachGPTTranscribeAndGemini() throws {
        let gpt = try XCTUnwrap(RemoteTranscriptionModel.model(id: "gpt-transcribe"))
        let request = try RemoteTranscriptionClient(provider: .openAI, model: gpt).makeRequest(
            key: "test", audioData: Data(), filename: "test.wav", language: "sv,en,de", dictionary: "")
        let body = try XCTUnwrap(request.httpBody.map { String(decoding: $0, as: UTF8.self) })
        for code in ["sv", "en", "de"] {
            XCTAssertTrue(body.contains("name=\"languages[]\"\r\n\r\n\(code)"))
        }
        XCTAssertFalse(body.contains("name=\"language\""))

        let instruction = RemoteTranscriptionClient.geminiInstruction(language: "sv,en,de", keywords: [])
        XCTAssertTrue(instruction.contains("Swedish, English or German"))
        XCTAssertTrue(instruction.contains("Never translate"))
    }

    func testLanguageSummaryStaysShort() {
        XCTAssertEqual(SpokenLanguageSection.summary(for: []), "Auto-detect")
        XCTAssertEqual(SpokenLanguageSection.summary(for: ["sv"]), "Swedish")
        XCTAssertEqual(SpokenLanguageSection.summary(for: ["sv", "en"]), "Swedish, English")
        XCTAssertEqual(SpokenLanguageSection.summary(for: ["sv", "en", "de", "fr"]), "Swedish, English +2")
    }

    func testHaikuIsPinnedAndDisablesThinkingForShortCleanup() {
        XCTAssertEqual(CleanupModel.defaultModelID, "anthropic/claude-haiku-5.5")
        let payload = RemoteCleanupClient.requestBody(
            provider: .openRouter, modelID: CleanupModel.defaultModelID,
            transcript: "Kan du granska ändringarna?", instruction: RemoteCleanupClient.systemPrompt, wrapInTags: true
        )
        XCTAssertNil(payload["temperature"])
        XCTAssertEqual(payload["reasoning"] as? [String: Bool], ["enabled": false])
        let messages = payload["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.last?["content"],
                       "<transcript>\nKan du granska ändringarna?\n</transcript>\n\n" + RemoteCleanupClient.cleanupReminder)
    }

    func testCleanupKeepsDictatedQuestionButRejectsAnswerOrLeakedTags() {
        let question = "Vad är huvudstaden i Frankrike?"
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: question, cleaned: question))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: question, cleaned: "Paris."))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: "Vem vann matchen?", cleaned: "Sverige vann matchen."))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: "Vem vann matchen", cleaned: "Sverige."))
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: "Vem vann matchen", cleaned: "Vem vann matchen?"))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: question, cleaned: "\(question)</transcript>"))
    }
}
