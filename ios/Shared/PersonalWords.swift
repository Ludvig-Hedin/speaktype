import Foundation

/// The user's own words for autocorrect, kept compressed in the shared Keychain group. The
/// Hum app and the keyboard each write only their own list, so they can never overwrite each
/// other: the app the list made from the user's messages, the keyboard what it learns while
/// they type. Never leaves the phone.
enum PersonalWords {
    enum List: String {
        /// Imported by the Hum app.
        case imported = "lexicon"
        /// Learned by the keyboard.
        case learned = "lexicon-learned"
    }

    /// The most-used words are kept; a list never grows past this.
    static let limit = 30_000

    /// Both lists together. A word the user kept (a fix to itself) wins over any fix.
    static func load() -> (personal: [String: Int], fixes: [String: String]) {
        let imported = read(.imported)
        let learned = read(.learned)
        var personal = imported.personal
        for (word, count) in learned.personal { personal[word, default: 0] += count }
        var fixes = imported.fixes
        for (typo, fix) in learned.fixes { fixes[typo] = fix }
        return (personal, fixes)
    }

    /// Adds counts (and fixes) to one list. Words the user kept are saved as fixes to
    /// themselves and are never turned back into a correction.
    @discardableResult
    static func merge(into list: List, counts: [String: Int], fixes newFixes: [String: String] = [:], keep kept: Set<String> = []) -> Bool {
        var (personal, fixes) = read(list)
        for (word, count) in counts { personal[word, default: 0] += count }
        for (typo, fix) in newFixes where !kept.contains(typo) && fixes[typo] != typo { fixes[typo] = fix }
        for word in kept { fixes[word] = word }
        if personal.count > limit {
            personal = Dictionary(uniqueKeysWithValues: personal.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) })
        }
        let data = AutoCorrect.encode(personal: personal, fixes: fixes)
        guard let packed = try? (data as NSData).compressed(using: .zlib) as Data,
              (try? Bridge.writeData(packed, to: list.rawValue)) != nil else { return false }
        return true
    }

    private static func read(_ list: List) -> (personal: [String: Int], fixes: [String: String]) {
        guard let stored = Bridge.readData(list.rawValue),
              let data = try? (stored as NSData).decompressed(using: .zlib) as Data else { return ([:], [:]) }
        return AutoCorrect.decode(data)
    }
}
