import XCTest
@testable import HumCore

final class EmojiCatalogTests: XCTestCase {
    func testCategoryPagesCoverTheCatalogExactlyOnce() {
        typealias Category = EmojiCatalog.Category
        let expected: [(Category, [String])] = [
            (.faces, ["😀", "👍🏾", "👨‍👩‍👧‍👦"]), (.animals, ["🐶", "🌲", "☀️"]),
            (.food, ["🍎", "🍕", "☕"]), (.activities, ["⚽", "🎳", "🏄🏿"]),
            (.travel, ["🚗", "🗽"]), (.objects, ["💡", "⌚"]), (.symbols, ["❤️", "1️⃣"]),
            (.flags, ["🏳️‍🌈", "🇸🇪"])
        ]
        XCTAssertEqual(Category.allCases, [.recent] + expected.map { $0.0 })
        var catalog: [String] = []
        for (category, samples) in expected {
            let page = EmojiCatalog.results(category: category, recent: ["🍒"])
            for sample in samples { XCTAssertTrue(page.contains(sample), sample) }
            XCTAssertEqual(page, EmojiCatalog.results(category: category, recent: []))
            catalog.append(contentsOf: page)
        }
        XCTAssertEqual(catalog.count, EmojiCatalog.all.count)
        XCTAssertEqual(Set(catalog), Set(EmojiCatalog.all))
    }

    func testRecentsFillOnePageWithoutSavingFallbacks() {
        let initial = EmojiCatalog.results(category: .recent, recent: [])
        XCTAssertEqual(initial, Array(EmojiCatalog.all.prefix(28)))
        let selected = ["🇸🇪", "😂", "🍒", "🇸🇪", "text"]
        let filled = EmojiCatalog.results(category: .recent, recent: selected)
        XCTAssertEqual(filled.count, 28)
        XCTAssertEqual(Set(filled).count, 28)
        XCTAssertEqual(Array(filled.prefix(4)), ["🇸🇪", "😂", "🍒", "❤️"])
        XCTAssertEqual(EmojiCatalog.recording("🍕", in: selected), ["🍕", "🇸🇪", "😂", "🍒"])
    }

    func testPartialSearchPreservesRankingAcrossCategories() {
        XCTAssertEqual(EmojiCatalog.results(query: "tumm up", recent: ["👍🏿"]).first, "👍🏿")
        XCTAssertEqual(EmojiCatalog.results(query: "flag sve", recent: []).first, "🇸🇪")
        XCTAssertEqual(EmojiCatalog.results(query: "hjärta röt", recent: []).first, "❤️")
        XCTAssertFalse(EmojiCatalog.results(query: "hund", recent: []).contains("💯"))
    }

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
