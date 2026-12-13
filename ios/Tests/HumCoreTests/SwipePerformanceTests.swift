import XCTest
@testable import HumCore

final class SwipePerformanceTests: XCTestCase {
    func testSharedEndpointsStillRequireOrderedInteriorKeys() {
        let engine = WordPredictions(personal: [
            "qåäq": 10, "qääåq": 50, "qåäåq": 120, "qåäx": 200,
            "qqqq": 50, "qå?äq": 500
        ])
        XCTAssertEqual(engine.swipe(keys: "QQÅÄÄQ", before: ""), ["qåäq"])
        XCTAssertEqual(engine.swipe(keys: "qäåq", before: ""), ["qääåq"])
        XCTAssertEqual(engine.swipe(keys: "qåäåq", before: "").first, "qåäåq")
        XCTAssertTrue(engine.swipe(keys: "qå?äq", before: "").isEmpty)
    }

    func testLongStrokeAndRepeatedKeysAtWordLimit() {
        let word = String(repeating: "qz", count: 24)
        let engine = WordPredictions(personal: [word: 10, word + "z": 100])
        let stroke = word.map { String(repeating: String($0), count: 4) }.joined()
        XCTAssertEqual(engine.swipe(keys: stroke, before: ""), [word])
        XCTAssertTrue(engine.swipe(keys: stroke + "z", before: "").isEmpty)
        XCTAssertTrue(engine.swipe(keys: String(repeating: "qz", count: 96), before: "").isEmpty)
    }
}
