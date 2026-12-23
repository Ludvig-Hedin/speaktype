import XCTest
@testable import HumCore

/// Same numbers every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var x = state
        x = (x ^ (x >> 33)) &* 0xff51afd7ed558ccd
        return x ^ (x >> 33)
    }
    mutating func gaussian() -> Double {
        let a = Double.random(in: 1e-9..<1, using: &self), b = Double.random(in: 0..<1, using: &self)
        return (-2 * log(a)).squareRoot() * cos(2 * .pi * b)
    }
}

final class SwipePerformanceTests: XCTestCase {
    /// A stroke the way a thumb draws it: misses key centres, cuts corners, jitters.
    static func sloppy(_ word: String, spread: Double, using random: inout SeededRandom) -> [CGPoint] {
        var targets: [(x: Double, y: Double)] = []
        for key in word {
            guard let at = AutoCorrect.position[key] else { return [] }
            targets.append((at.x + 0.5 + random.gaussian() * spread, at.y + 0.5 + random.gaussian() * spread * 0.7))
        }
        var path: [(x: Double, y: Double)] = []
        for (a, b) in zip(targets, targets.dropFirst()) {
            for step in 0..<8 { path.append((a.x + (b.x - a.x) * Double(step) / 8, a.y + (b.y - a.y) * Double(step) / 8)) }
        }
        path.append(targets[targets.count - 1])
        // Rounded corners.
        return path.indices.map { index in
            let window = path[max(0, index - 2)...min(path.count - 1, index + 2)]
            let edge = index < 2 || index > path.count - 3
            return edge ? CGPoint(x: path[index].x, y: path[index].y)
                : CGPoint(x: window.map(\.x).reduce(0, +) / Double(window.count), y: window.map(\.y).reduce(0, +) / Double(window.count))
        }
    }

    func testSloppySwipesFindTheWord() {
        let engine = WordPredictions(personal: [:])
        var random = SeededRandom(state: 7)
        let words = Lexicon.words.filter { $0.value.frequency > 1.1 && $0.key.count >= 3 && !Lexicon.neverOffered.contains($0.key) }.keys.sorted()
        XCTAssertGreaterThan(words.count, 400)
        for (spread, wantFirst, wantAny) in [(0.12, 0.9, 0.98), (0.25, 0.8, 0.95)] {
            var first = 0, any = 0, tried = 0
            for word in words where tried < 400 || words.count < 400 {
                guard Int.random(in: 0..<words.count, using: &random) < 400 else { continue }
                let path = Self.sloppy(word, spread: spread, using: &random)
                guard !path.isEmpty else { continue }
                tried += 1
                let language = Lexicon.words[word]?.language
                let found = engine.swipe(points: path, before: language == "en" ? "I think the " : "jag tror att ")
                if found.first == word { first += 1 }
                if found.contains(word) { any += 1 }
            }
            print("SWIPE spread \(spread): first \(first)/\(tried), top three \(any)/\(tried)")
            XCTAssertGreaterThan(Double(first) / Double(tried), wantFirst)
            XCTAssertGreaterThan(Double(any) / Double(tried), wantAny)
        }
    }

    func testDecodingIsFastEnoughAtFingerUp() {
        let engine = WordPredictions(personal: [:])
        WordPredictions.warmUp()
        var random = SeededRandom(state: 3)
        let paths = ["förstås", "international", "kanske", "sommar", "att"].map { Self.sloppy($0, spread: 0.2, using: &random) }
        let start = Date()
        for _ in 0..<4 { for path in paths { _ = engine.swipe(points: path, before: "jag ") } }
        let each = Date().timeIntervalSince(start) / 20 * 1000
        print("SWIPE decode \(each) ms (debug build)")
        XCTAssertLessThan(each, 250)
    }

    func testVeryLongStrokeIsHarmless() {
        let points = (0..<2_000).map { CGPoint(x: 5 + 5 * sin(Double($0)), y: 1.5 + cos(Double($0))) }
        _ = WordPredictions(personal: [:]).swipe(points: points, before: "")
        XCTAssertTrue(WordPredictions(personal: [:]).swipe(points: [], before: "").isEmpty)
    }
}
