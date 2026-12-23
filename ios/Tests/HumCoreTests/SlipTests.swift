import XCTest
@testable import HumCore

/// How often everyday slips are put right with the real word list, and how often good words are left alone.
final class SlipTests: XCTestCase {
    private func engine(_ language: String) -> AutoCorrect {
        var engine = AutoCorrect(isWord: { _ in false })
        engine.frequency = { Lexicon.words[$0]?.frequency }
        engine.fitsLanguage = { Lexicon.words[$0]?.language == language }
        engine.language = language
        return engine
    }

    func testEverydaySlipsAreFixed() {
        var random = SeededRandom(state: 11)
        for language in ["sv", "en"] {
            let engine = engine(language)
            let words = Lexicon.words.filter { $0.value.language == language && $0.value.frequency > 1 && $0.key.count >= 4 }.keys.sorted()
            var fixed = 0, slips = 0
            for word in words {
                var letters = Array(word)
                let index = Int.random(in: 1..<letters.count, using: &random)
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<6:
                    guard let near = AutoCorrect.neighbours[letters[index]]?.filter({ $0.1 <= 1 }).sorted(by: { $0.0 < $1.0 }).randomElement(using: &random) else { continue }
                    letters[index] = near.0
                case 6..<8: letters.remove(at: index)
                case 8: letters.swapAt(index, index - 1)
                default: letters.insert(letters[index], at: index)
                }
                let typed = String(letters)
                guard typed != word, Lexicon.words[typed] == nil else { continue }
                slips += 1
                if engine.correction(for: typed) == word { fixed += 1 }
            }
            print("SLIPS \(language): fixed \(fixed)/\(slips)")
            XCTAssertGreaterThan(Double(fixed) / Double(slips), 0.8)
        }
    }

    func testNamedSlips() {
        let sv = engine("sv"), en = engine("en")
        for (typed, want) in [("oxh", "och"), ("jqg", "jag"), ("nagot", "något"), ("kansek", "kanske"), ("imorgin", "imorgon"), ("tacj", "tack")] {
            XCTAssertEqual(sv.correction(for: typed), want, typed)
        }
        for (typed, want) in [("teh", "the"), ("dont", "don't"), ("Im", "I'm"), ("i", "I"), ("becuase", "because"), ("tomorriw", "tomorrow")] {
            XCTAssertEqual(en.correction(for: typed), want, typed)
        }
        XCTAssertNil(sv.correction(for: "i"))
        for typed in ["goran", "hira", "nogger"] {
            XCTAssertFalse(Lexicon.neverOffered.contains(sv.correction(for: typed) ?? ""), typed)
        }
        XCTAssertNil(WordPredictions.preferredLanguage(before: "btw "))
        // Odd little dictionary words never replace what was typed.
        var odd = sv
        odd.isWord = { $0 == "ugg" }
        XCTAssertNotEqual(odd.correction(for: "jgg"), "ugg")
        for word in ["och", "tangentbord", "helgen", "the", "meeting", "oxå", "osv", "mvh", "obs", "slut"] { XCTAssertNil(sv.correction(for: word), word) }
    }
}
