import XCTest
@testable import HumCore

final class KeyAlternativesTests: XCTestCase {
    func testSlideToAccentAndBack() {
        let options = KeyAlternatives.choices(for: "e", uppercase: false)
        XCTAssertEqual(options.first, "e")
        XCTAssertTrue(options.contains("é"))
        XCTAssertTrue(KeyAlternatives.choices(for: "e", uppercase: true).contains("É"))
        XCTAssertTrue(KeyAlternatives.choices(for: "a", uppercase: true).contains("Å"))
        XCTAssertTrue(KeyAlternatives.choices(for: "o", uppercase: true).contains("Ö"))
        XCTAssertEqual(KeyAlternatives.choices(for: "x", uppercase: false), ["x"])
        XCTAssertTrue(KeyAlternatives.choices(for: "0", uppercase: false).contains("°"))
    }

    func testOptionsAlwaysFitAndStartAtBase() {
        for available: CGFloat in [320, 375, 390, 402, 430] {
            for keys in AutoCorrect.rows {
                for (column, character) in keys.enumerated() {
                    let unit = (available - 6) / 11
                    let x = 3 + (CGFloat(column) + (keys == "zxcvbnm" ? 2.5 : 0.5)) * unit
                    let options = KeyAlternatives.choices(for: String(character), uppercase: false)
                    let row = KeyAlternatives.Row(choices: options, center: x, available: available, pitch: unit)
                    XCTAssertGreaterThanOrEqual(row.origin, 6)
                    XCTAssertLessThanOrEqual(row.origin + row.width * CGFloat(options.count), available - 5.99)
                    XCTAssertEqual(row.labels[row.selection(at: x)], String(character))
                    for down in [x - unit * 0.46, x + unit * 0.46] {
                        XCTAssertEqual(row.selection(at: down, from: down), row.base)
                        XCTAssertEqual(row.selection(at: down + 6, from: down), row.base)
                    }
                    for index in row.labels.indices {
                        XCTAssertEqual(row.selection(at: row.origin + (CGFloat(index) + 0.5) * row.width), index)
                    }
                    XCTAssertEqual(row.selection(at: -99), 0)
                    XCTAssertEqual(row.selection(at: available + 99), options.count - 1)
                }
            }
        }
    }

    func testFastPrefixIndexKeepsRankingAndLongerChoices() {
        let words = WordPredictions(personal: ["fikasekund": 9, "fikatest": 7, "fikamugg": 6, "fikaläge": 5])
        XCTAssertTrue(words.suggestions(before: "fi").contains("fikasekund"))
        XCTAssertTrue(words.suggestions(before: "fikal").contains("fikaläge"))
        XCTAssertEqual(words.suggestions(before: "fikamugg"), [])
    }
}
