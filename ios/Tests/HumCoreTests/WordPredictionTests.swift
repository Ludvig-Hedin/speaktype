import XCTest
@testable import HumCore

final class WordPredictionTests: XCTestCase {
    private let predictions = WordPredictions(personal: [:])

    func testSwitchesLanguagesWithinTheSameSentence() {
        XCTAssertEqual(WordPredictions.preferredLanguage(before: "Jag tänker att we should "), "en")
        XCTAssertEqual(WordPredictions.preferredLanguage(before: "Can we ses på "), "sv")
        XCTAssertNil(WordPredictions.preferredLanguage(before: "I "))
        XCTAssertNil(WordPredictions.preferredLanguage(before: "😅"))
        XCTAssertEqual(predictions.suggestions(before: "Jag tror att we can ").first, "do")
        XCTAssertEqual(predictions.suggestions(before: "Thanks, vi ses ").first, "imorgon")
        XCTAssertEqual(predictions.suggestions(before: "Vi ses i ").first, "dag")
        XCTAssertEqual(predictions.suggestions(before: "I ").first, "am")
    }

    func testNextWordAndCompletionUseTheSameContext() {
        XCTAssertEqual(predictions.suggestions(before: "Jag är på ").first, "väg")
        XCTAssertEqual(predictions.suggestions(before: "Jag är på vä").first, "väg")
        XCTAssertEqual(predictions.suggestions(before: "How are ").first, "you")
        XCTAssertEqual(predictions.suggestions(before: "How are yo").first, "you")
        XCTAssertEqual(predictions.suggestions(before: "I love yo").first, "you")
        XCTAssertEqual(predictions.suggestions(before: "Sven").first, "Svenska")
        XCTAssertEqual(predictions.suggestions(before: "HELL").first, "HELLO")
        XCTAssertTrue(predictions.suggestions(before: "hello@exa").isEmpty)
        XCTAssertTrue(predictions.suggestions(before: "https://exa").isEmpty)
    }

    func testPersonalWordsAndBoundedResults() {
        let local = WordPredictions(personal: ["fikastund": 30, "fika": 200, "fikpaus": 9, "fikon": 3, "fikx": 1])
        XCTAssertEqual(local.suggestions(before: "Fik"), ["Fika", "Fikastund", "Fikpaus"])
        XCTAssertTrue(local.suggestions(before: "fikx").isEmpty)
        XCTAssertEqual(local.swipe(keys: "fikastund", before: "").first, "fikastund")
    }

    func testSwipeAccountsForCrossedKeysAndRepeatedLetters() {
        XCTAssertEqual(predictions.swipe(keys: "jhgfdsaasdfg", before: "").first, "jag")
        XCTAssertEqual(predictions.swipe(keys: "helo", before: "say ").first, "hello")
        XCTAssertEqual(predictions.swipe(keys: "på", before: "jag är ").first, "på")
        XCTAssertEqual(predictions.swipe(keys: "kommer", before: "jag ").first, "kommer")
        XCTAssertTrue(predictions.swipe(keys: "h", before: "").isEmpty)
        XCTAssertTrue(predictions.swipe(keys: "qqqq", before: "").isEmpty)
    }

    func testLanguageRanksSlipsButKeepsValidWordsInEitherLanguage() {
        var engine = AutoCorrect { ["hen", "hej"].contains($0) }
        engine.fitsLanguage = { $0 == "hej" }
        XCTAssertEqual(engine.correction(for: "he"), "hej")
        engine.fitsLanguage = { $0 == "hen" }
        XCTAssertEqual(engine.correction(for: "he"), "hen")
        XCTAssertNil(engine.correction(for: "hej"))
    }

    func testInsertionAndDelayedHostEvents() {
        let doc = UUID()
        func field(_ before: String, _ after: String = "") -> KeyboardContext {
            KeyboardContext(document: doc, before: before, following: after)
        }
        let proposal = PredictionInput(context: field("He", "!"), replacing: "He", words: ["Hej"])
        XCTAssertEqual(proposal.inserting("Hej", swipe: false), "Hej")
        let completed = proposal.afterInserting("Hej", choices: [])
        XCTAssertTrue(completed.pending(field("H", "!")))
        XCTAssertFalse(completed.matches(field("H", "!")))
        XCTAssertFalse(completed.pending(field("H", "x")))
        let start = PredictionInput(context: field("Hi"), replacing: "", words: [])
        let word = start.inserting("there", swipe: true)
        XCTAssertEqual(word, " there ")
        let result = start.afterInserting(word, choices: ["there"])
        XCTAssertTrue(result.pending(field("Hi")))
        XCTAssertFalse(result.matches(field("Hi")))
        XCTAssertTrue(result.matches(field("Hi there ")))
        XCTAssertFalse(result.matches(field("Hi there ", "x")))
        XCTAssertFalse(result.matches(KeyboardContext(document: UUID(), before: "Hi there ", following: "")))
        XCTAssertEqual(result.inserting("then", swipe: true), " then ")
        for text in ["@", "#id", "example.com", "name@dom", "https://", "123test"] {
            XCTAssertNil(PredictionInput.prefix(in: text))
        }
    }
}

extension WordPredictions {
    /// A perfect stroke through the middle of each key.
    func swipe(keys: String, before: String) -> [String] {
        swipe(points: keys.compactMap { AutoCorrect.position[$0] }.map { CGPoint(x: $0.x + 0.5, y: $0.y + 0.5) }, before: before)
    }
}
