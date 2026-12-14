import XCTest
@testable import HumCore

final class AutoCorrectTests: XCTestCase {
    private let dictionary: Set<String> = ["jag", "hej", "kommer", "den", "bra", "och", "att", "kanske", "en", "är", "tack", "ta"]
    private var engine: AutoCorrect {
        AutoCorrect(personal: ["jag": 8000, "den": 2900, "dn": 5, "oxå": 216, "braa": 75, "bra": 2200, "och": 7000, "att": 4700],
                    fixes: ["fårga": "fråga"],
                    isWord: { [dictionary] in dictionary.contains($0) })
    }

    func testMissedKey() {
        XCTAssertEqual(engine.correction(for: "jg"), "jag")
        XCTAssertEqual(engine.correction(for: "kanse"), "kanske")
    }

    func testBoundedDictionaryQueriesAtWordEnd() {
        var checked: [String] = []
        var requested: [String] = []
        var bounded = AutoCorrect { word in
            checked.append(word)
            return word == "hej"
        }
        bounded.fitsLanguage = { _ in XCTFail("Guesses already contain the language"); return false }
        let guesses: (String) -> AutoCorrect.Guesses = { word in
            requested.append(word)
            var result = AutoCorrect.Guesses()
            result.add(["hen", "something"], preferredLanguage: false)
            result.add(["Hej"], preferredLanguage: true)
            return result
        }
        XCTAssertNil(bounded.correction(for: "hej", guesses: guesses))
        XCTAssertEqual(bounded.correction(for: "He", guesses: guesses), "Hej")
        XCTAssertNil(bounded.correction(for: "qwertyuiop", guesses: guesses))
        XCTAssertEqual(checked, ["hej", "he", "qwertyuiop"])
        XCTAssertEqual(requested, ["he", "qwertyuiop"])
    }

    func testBoundedGuessesMustStillMatchTheKeyboardAndPersonalWords() {
        let bounded = AutoCorrect(personal: ["jag": 500, "kommer": 30], isWord: { _ in false })
        var guesses = AutoCorrect.Guesses()
        guesses.add(["kommer", "kan", "kanske"], preferredLanguage: true)
        XCTAssertEqual(bounded.correction(for: "jg") { _ in guesses }, "jag")
        XCTAssertEqual(bounded.correction(for: "kinmer") { _ in guesses }, "kommer")
        XCTAssertEqual(bounded.correction(for: "kinmer") { _ in .init() }, "kommer")
        XCTAssertNil(bounded.correction(for: "kinner") { _ in guesses })
        XCTAssertNil(bounded.correction(for: "kollor") { _ in guesses })
        XCTAssertNil(bounded.correction(for: "komxyz") { _ in guesses })
        XCTAssertNil(bounded.correction(for: "kanse") { _ in .init() })
        var longList = AutoCorrect.Guesses()
        longList.add(Array(repeating: "hej", count: 8) + ["jag"], preferredLanguage: true)
        XCTAssertEqual(longList.words, ["hej"])
    }

    func testNeighbouringKey() {
        XCTAssertEqual(engine.correction(for: "hrj"), "hej")
        XCTAssertEqual(engine.correction(for: "ocj"), "och")
        XCTAssertEqual(engine.correction(for: "taxk"), "tack")
    }

    func testSwappedKeysKeepCapital() {
        XCTAssertEqual(engine.correction(for: "Komemr"), "Kommer")
        XCTAssertEqual(engine.correction(for: "JG"), "JAG")
    }

    func testKnownWordsStay() {
        XCTAssertNil(engine.correction(for: "kommer"))
        XCTAssertNil(engine.correction(for: "oxå"), "the user's own slang")
        XCTAssertNil(engine.correction(for: "braa"), "written often on purpose")
        XCTAssertNil(engine.correction(for: "ta"))
    }

    func testRareSlipOfACommonWordIsFixed() {
        XCTAssertEqual(engine.correction(for: "dn"), "den")
    }

    func testLearnedFixes() {
        XCTAssertEqual(engine.correction(for: "fårga"), "fråga")
        XCTAssertEqual(engine.correction(for: "Fårga"), "Fråga")
    }

    func testLeavesUnclearWordsAlone() {
        XCTAssertNil(engine.correction(for: "x"), "one letter")
        XCTAssertNil(engine.correction(for: "qzxqzx"), "nothing close")
        XCTAssertNil(engine.correction(for: "h3j"), "not only letters")
    }

    func testAWordTheUserKeptIsNeverChanged() {
        var kept = engine
        kept.fixes["dn"] = "dn"
        XCTAssertNil(kept.correction(for: "dn"), "undoing a fix keeps the word, however common its neighbour")
    }

    func testVeryLongWordsAreLeftAlone() {
        XCTAssertNil(engine.correction(for: "abcdefghijklmnopq"))
    }

    func testNeighboursFollowTheSwedishLayout() {
        XCTAssertTrue(AutoCorrect.areNeighbours("e", "r"))
        XCTAssertTrue(AutoCorrect.areNeighbours("z", "d"), "z sits under d")
        XCTAssertTrue(AutoCorrect.areNeighbours("ö", "ä"))
        XCTAssertFalse(AutoCorrect.areNeighbours("q", "p"))
    }

    func testSavedListRoundTrips() {
        let data = AutoCorrect.encode(personal: ["jag": 3, "oxå": 9], fixes: ["dn": "den"])
        let back = AutoCorrect.decode(data)
        XCTAssertEqual(back.personal, ["jag": 3, "oxå": 9])
        XCTAssertEqual(back.fixes, ["dn": "den"])
    }
}

final class KeyboardContextTests: XCTestCase {
    private let document = UUID()

    func testDelayedCallbacksDuringReplacementDoNotAuthorizePartialUndo() {
        let final = KeyboardContext(document: document, before: "Säg hej! ", following: " sen")
        for before in ["Säg hrj!", "Säg hrj", "Säg hr", "Säg h", "Säg ", "Säg hej!", "Säg hej! "] {
            XCTAssertTrue(final.acceptsUpdate(document: document, before: before, started: "Säg hrj!", removedCount: 4))
            let current = KeyboardContext(document: document, before: before, following: " sen")
            XCTAssertEqual(final.matches(current), before == final.before)
        }
        XCTAssertFalse(final.acceptsUpdate(document: document, before: "Säg", started: "Säg hrj!", removedCount: 4))
    }

    func testMatchingTextInAnotherFieldCannotKeepOrUndoCorrection() {
        let other = UUID()
        let final = KeyboardContext(document: document, before: "hej ", following: "")
        for before in ["hrj", "hej", "hej "] {
            XCTAssertFalse(final.acceptsUpdate(document: other, before: before, started: "hrj", removedCount: 3))
        }
        XCTAssertFalse(final.matches(KeyboardContext(document: other, before: "hej ", following: "")))
        XCTAssertFalse(final.matches(KeyboardContext(document: document, before: "hej ", following: "ny text")))
    }

    func testReturnAndLongContextWindow() {
        let final = KeyboardContext(document: document, before: "En tillräckligt lång mening med hej\n", following: "")
        let suffix = String(final.before.suffix(24))
        XCTAssertTrue(final.matches(KeyboardContext(document: document, before: suffix, following: "")))
        XCTAssertFalse(final.matches(KeyboardContext(document: document, before: "hej\n", following: "")))
        XCTAssertTrue(final.acceptsUpdate(document: document, before: String(suffix.dropLast()),
                                          started: "En tillräckligt lång mening med hrj", removedCount: 3))
    }
}
