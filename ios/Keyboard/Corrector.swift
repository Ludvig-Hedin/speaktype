import UIKit

/// The keyboard's autocorrect. When a word ends with a space or return, it fixes a slip of the
/// finger in it, using the user's own words and the Swedish and English dictionaries. Delete
/// right after a fix brings the typed word back, and the keyboard never changes that word again.
@MainActor
final class Corrector {
    struct Fix {
        let typed: String
        let corrected: String
        /// The text before and after the cursor right after the fix, and when it was made, so
        /// undo only acts at that spot, right away.
        let after: String
        let following: String
        let made: Date
        /// The text before the cursor just before the fix.
        let started: String
        /// What follows the word: punctuation typed after it, then the separator.
        let tail: String
    }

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
        for word in kept { engine.fixes[word] = word }
    }

    func save() {
        guard !learned.isEmpty || !kept.isEmpty else { return }
        // Keep what was learned when the save fails, so the next close tries again.
        guard PersonalWords.merge(into: .learned, counts: learned, keep: kept) else { return }
        learned = [:]
        kept = []
    }

    // MARK: - Typing

    /// Called just before `separator` (space or return) is typed: fixes the word before the
    /// cursor, with any punctuation after it, if it was a slip, and otherwise learns it.
    /// Returns the text before the cursor as it will be once the separator is in.
    @discardableResult
    func wordEnded(proxy: UITextDocumentProxy, separator: String) -> String {
        lastFix = nil
        let before = proxy.documentContextBeforeInput ?? ""
        guard isAllowed(in: proxy), let (typed, punctuation) = Self.lastWord(before) else { return before + separator }
        if let corrected = engine.correction(for: typed), corrected != typed {
            for _ in 0..<(typed.count + punctuation.count) { proxy.deleteBackward() }
            proxy.insertText(corrected + punctuation)
            let after = String(before.dropLast(typed.count + punctuation.count)) + corrected + punctuation + separator
            lastFix = Fix(typed: typed, corrected: corrected, after: after,
                          following: proxy.documentContextAfterInput ?? "", made: Date(), started: before,
                          tail: punctuation + separator)
            return after
        }
        learn(typed, by: 1)
        return before + separator
    }

    /// Delete right after a fix, at the same spot: puts the typed word back (with its
    /// punctuation, without the separator) and remembers that the user meant it. Returns false
    /// when there was nothing to undo.
    func undoIfJustFixed(proxy: UITextDocumentProxy) -> Bool {
        guard let fix = lastFix else { return false }
        lastFix = nil
        let before = proxy.documentContextBeforeInput ?? ""
        guard Self.sameSpot(before, fix.after), (proxy.documentContextAfterInput ?? "") == fix.following,
              Date().timeIntervalSince(fix.made) < Self.undoWindow, (proxy.selectedText ?? "").isEmpty else { return false }
        for _ in 0..<(fix.corrected.count + fix.tail.count) { proxy.deleteBackward() }
        proxy.insertText(fix.typed + fix.tail.dropLast())
        let word = fix.typed.lowercased()
        learn(fix.typed, by: AutoCorrect.knownCount)
        engine.fixes[word] = word
        kept.insert(word)
        return true
    }

    func otherKey() { lastFix = nil }

    /// The user moved the cursor: the fix can no longer be undone with delete.
    func cursorMoved() {
        guard let fix = lastFix else { return }
        let before = controllerBefore?() ?? fix.after
        // iOS may still show the text from just before the fix or before the separator.
        let states = [fix.after, String(fix.after.dropLast(1)), fix.started]
        if !states.contains(where: { Self.sameSpot(before, $0) }) { lastFix = nil }
    }

    /// Reads the text before the cursor (set by the keyboard).
    var controllerBefore: (() -> String?)?

    /// Undo works this long after a fix, like Apple's.
    static let undoWindow: TimeInterval = 15

    // MARK: - Helpers

    private func learn(_ typed: String, by count: Int) {
        let word = typed.lowercased()
        guard word.count >= 2, word.allSatisfy({ AutoCorrect.position[$0] != nil }) else { return }
        learned[word, default: 0] += count
        engine.personal[word, default: 0] += count
    }

    /// No fixing in fields that ask for none, or for addresses, links and codes; never with a
    /// selection or with the cursor inside a word.
    private func isAllowed(in proxy: UITextDocumentProxy) -> Bool {
        if !(proxy.selectedText ?? "").isEmpty { return false }
        if let next = proxy.documentContextAfterInput?.first, next.isLetter || next.isNumber { return false }
        if proxy.autocorrectionType == .no { return false }
        switch proxy.keyboardType {
        case .URL, .emailAddress, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad: return false
        default: break
        }
        let blocked: [UITextContentType] = [.username, .password, .newPassword, .oneTimeCode, .emailAddress, .URL]
        if let type = proxy.textContentType ?? nil, blocked.contains(type) { return false }
        return true
    }

    /// The letters right before the cursor, and one punctuation mark typed after them, unless
    /// they're part of an address, tag or code.
    static func lastWord(_ before: String) -> (word: String, punctuation: String)? {
        var text = Substring(before)
        var punctuation = ""
        if let last = text.last, ".,!?:;".contains(last) {
            punctuation = String(last)
            text = text.dropLast()
        }
        let word = String(text.reversed().prefix { $0.isLetter }.reversed())
        guard !word.isEmpty else { return nil }
        if let previous = text.dropLast(word.count).last,
           "@#/_.-:\\".contains(previous) || previous.isNumber { return nil }
        return (word, punctuation)
    }

    /// Whether the cursor is still where the fix left it. iOS shows the keyboard only the last
    /// part of long text, so the start may have scrolled out; the end still matches.
    static func sameSpot(_ before: String, _ expected: String) -> Bool {
        if before == expected { return true }
        return before.count >= 20 && expected.hasSuffix(before)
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
