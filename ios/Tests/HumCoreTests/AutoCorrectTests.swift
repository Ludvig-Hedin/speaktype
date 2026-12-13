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
