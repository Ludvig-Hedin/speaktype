import XCTest
@testable import HumCore

final class EmojiCatalogTests: XCTestCase {
    func testPickerHasUniqueSingleCharactersAcrossCategories() {
        let catalog = EmojiCatalog.all
        XCTAssertGreaterThan(catalog.count, 2_000)
        XCTAssertEqual(catalog.count, Set(catalog).count)
        XCTAssertTrue(catalog.allSatisfy { $0.count == 1 && $0.unicodeScalars.first?.properties.isEmoji == true })
        for symbol in ["😂", "❤️", "👍🏾", "👨‍👩‍👧‍👦", "🧑‍💻", "🐾", "🍕", "🎳", "🗽", "🏳️‍🌈", "🇸🇪", "1️⃣"] {
            XCTAssertTrue(catalog.contains(symbol), symbol)
        }
    }

    func testBilingualQueriesAndWholeEmoji() {
        for (query, expected) in [
            ("  TUMMEN   UPP  ", "👍"), ("thumbs up", "👍"), ("skratt", "😂"), ("laugh", "😂"),
            ("hjarta", "❤️"), ("blått hjärta", "💙"), ("red heart", "❤️"), ("hund", "🐶"),
            ("öl", "🍺"), ("bowling", "🎳"), ("Sverige", "🇸🇪"), ("Sweden", "🇸🇪"), ("👍🏽", "👍🏽")
        ] {
            XCTAssertEqual(EmojiCatalog.results(query: query, recent: ["🍒"]).first, expected, query)
        }
        XCTAssertEqual(EmojiCatalog.results(query: "🏳️‍🌈", recent: []), ["🏳️‍🌈"])
        XCTAssertTrue(EmojiCatalog.results(query: "xyzzy", recent: ["🍕"]).isEmpty)
    }

    func testRecentEmojiMoveToFrontOnceAndIgnoreUnknownText() {
        let recent = EmojiCatalog.recording("👨‍👩‍👧‍👦", in: ["🔥", "👨‍👩‍👧‍👦", "abc", "🔥", "🇸🇪"])
        XCTAssertEqual(recent, ["👨‍👩‍👧‍👦", "🔥", "🇸🇪"])
        let results = EmojiCatalog.results(query: "  ", recent: recent)
        XCTAssertEqual(Array(results.prefix(3)), recent)
        XCTAssertEqual(results.count, EmojiCatalog.all.count)
        XCTAssertEqual(Set(results), Set(EmojiCatalog.all))
        XCTAssertEqual(EmojiCatalog.recording("🍕", in: EmojiCatalog.all).count, 24)
        XCTAssertEqual(EmojiCatalog.results(query: "tummen", recent: ["👎🏾", "🇸🇪"]).first, "👎🏾")
    }
}
