import UIKit

/// The keyboard's autocorrect. When a word ends (space, return or punctuation) it fixes a slip
/// of the finger, using the user's own words and the Swedish and English dictionaries. Delete
/// right after a fix brings the typed word back, and the keyboard learns to leave it alone.
@MainActor
final class Corrector {
    struct Fix { let typed: String; let corrected: String; let separator: String }

    /// The fix just made, until the next key.
    private(set) var lastFix: Fix?
    private var engine = AutoCorrect(isWord: { _ in false })
    private let checker = UITextChecker()
    private let languages: [String]
    private var cache: [String: Bool] = [:]
    /// Words typed since the list was loaded, saved when the keyboard closes.
    private var learned: [String: Int] = [:]
    private var kept: Set<String> = []

    init() {
        let available = UITextChecker.availableLanguages
        languages = ["sv", "en"].compactMap { prefix in
            available.first { $0 == prefix } ?? available.first { $0.hasPrefix(prefix + "_") || $0.hasPrefix(prefix + "-") }
        }
        engine.isWord = { [weak self] word in self?.isDictionaryWord(word) ?? false }
    }

    /// Reads the user's words (only reachable with Full Access).
    func load() {
        let saved = PersonalWords.load()
        engine.personal = saved.personal
        engine.fixes = saved.fixes
        for (word, count) in learned { engine.personal[word, default: 0] += count }
        for word in kept { engine.fixes[word] = nil }
    }

    func save() {
        guard !learned.isEmpty || !kept.isEmpty else { return }
        PersonalWords.merge(counts: learned, keep: kept)
        learned = [:]
        kept = []
    }

    // MARK: - Typing

    /// Called just before `separator` is typed: fixes the word before the cursor if it was a
    /// slip, and otherwise learns it.
    func wordEnded(proxy: UITextDocumentProxy, separator: String) {
        lastFix = nil
        guard isAllowed(in: proxy), let typed = Self.lastWord(proxy.documentContextBeforeInput ?? "") else { return }
        if let corrected = engine.correction(for: typed), corrected != typed {
            for _ in typed { proxy.deleteBackward() }
            proxy.insertText(corrected)
            lastFix = Fix(typed: typed, corrected: corrected, separator: separator)
        } else {
            learn(typed, by: 1)
        }
    }

    /// Delete right after a fix: puts the typed word back, without the separator, and
    /// remembers that the user meant it. Returns false when there was nothing to undo.
    func undoIfJustFixed(proxy: UITextDocumentProxy) -> Bool {
        guard let fix = lastFix else { return false }
        lastFix = nil
        let before = proxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(fix.corrected + fix.separator) else { return false }
        for _ in 0..<(fix.corrected.count + fix.separator.count) { proxy.deleteBackward() }
        proxy.insertText(fix.typed)
        let word = fix.typed.lowercased()
        learn(fix.typed, by: AutoCorrect.knownCount)
        engine.fixes[word] = nil
        kept.insert(word)
        return true
    }

    func otherKey() { lastFix = nil }

    // MARK: - Helpers

    private func learn(_ typed: String, by count: Int) {
        let word = typed.lowercased()
        guard word.count >= 2, word.allSatisfy({ AutoCorrect.position[$0] != nil }) else { return }
        learned[word, default: 0] += count
        engine.personal[word, default: 0] += count
    }

    /// No fixing in fields that ask for none, or for addresses, links and codes.
    private func isAllowed(in proxy: UITextDocumentProxy) -> Bool {
        if proxy.autocorrectionType == .no { return false }
        switch proxy.keyboardType {
        case .URL, .emailAddress, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad: return false
        default: break
        }
        let blocked: [UITextContentType] = [.username, .password, .newPassword, .oneTimeCode, .emailAddress, .URL]
        if let type = proxy.textContentType ?? nil, blocked.contains(type) { return false }
        return true
    }

    /// The letters right before the cursor, unless they're part of an address, tag or code.
    static func lastWord(_ before: String) -> String? {
        let word = String(before.reversed().prefix { $0.isLetter }.reversed())
        guard !word.isEmpty else { return nil }
        let previous = before.dropLast(word.count).last
        if let previous, "@#/_.-:\\".contains(previous) || previous.isNumber || previous.isLetter { return nil }
        return word
    }

    private func isDictionaryWord(_ word: String) -> Bool {
        if let known = cache[word] { return known }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let known = languages.contains { language in
            checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location == NSNotFound
        }
        if cache.count > 5_000 { cache.removeAll() }
        cache[word] = known
        return known
    }
}
