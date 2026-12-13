import Foundation

/// The user's own words for autocorrect, kept compressed in the shared Keychain group so the
/// Hum app (which imports the list made from their messages) and the keyboard (which learns
/// while they type) both reach it. Never leaves the phone.
enum PersonalWords {
    private static let name = "lexicon"
    /// The newest words are kept; the list never grows past this.
    static let limit = 30_000

    static func load() -> (personal: [String: Int], fixes: [String: String]) {
        guard let stored = Bridge.readData(name),
              let data = try? (stored as NSData).decompressed(using: .zlib) as Data else { return ([:], [:]) }
        return AutoCorrect.decode(data)
    }

    /// Adds counts (and fixes) to what is saved, so the app and the keyboard never overwrite
    /// each other's words. A fix is dropped once the user keeps the word itself.
    @discardableResult
    static func merge(counts: [String: Int], fixes newFixes: [String: String] = [:], keep kept: Set<String> = []) -> Bool {
        var (personal, fixes) = load()
        for (word, count) in counts { personal[word, default: 0] += count }
        // A word the user kept (a fix to itself) is never turned back into a correction.
        for (typo, fix) in newFixes where !kept.contains(typo) && fixes[typo] != typo { fixes[typo] = fix }
        for word in kept { fixes[word] = word }
        if personal.count > limit {
            personal = Dictionary(uniqueKeysWithValues: personal.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) })
        }
        let data = AutoCorrect.encode(personal: personal, fixes: fixes)
        guard let packed = try? (data as NSData).compressed(using: .zlib) as Data,
              (try? Bridge.writeData(packed, to: name)) != nil else { return false }
        return true
    }
}
