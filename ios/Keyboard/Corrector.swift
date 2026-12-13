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
        let context: KeyboardContext
        let made: Date
        /// The text before the cursor just before the fix.
        let started: String
        let deleted: Int
        /// What follows the word: punctuation typed after it, then the separator.
        let tail: String
    }

    /// The fix just made, until the next key.
    private(set) var lastFix: Fix?
    private var engine = AutoCorrect(isWord: { _ in false })
    private(set) var predictions = WordPredictions(personal: [:])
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
    private var loading: Task<Void, Never>?
    private var canLearn: @MainActor () -> Bool = { false }

    func load(fullAccess: @escaping @MainActor () -> Bool, ready: @escaping @MainActor () -> Void) {
        loading?.cancel()
        loading = nil
        canLearn = fullAccess
        guard fullAccess() else {
            engine.personal = [:]
            engine.fixes = [:]
            predictions = WordPredictions(personal: [:])
            return
        }
        loading = Task { [weak self] in
            let (saved, index) = await Task.detached(priority: .userInitiated) {
                let words = PersonalWords.load()
                return (words, WordPredictions(personal: words.personal))
            }.value
            guard let self, !Task.isCancelled else { return }
            loading = nil
            guard fullAccess() else {
                engine.personal = [:]
                engine.fixes = [:]
                predictions = WordPredictions(personal: [:])
                ready()
                return
            }
            engine.personal = saved.personal
            engine.fixes = saved.fixes
            // Preserve pending edits if a previous save failed.
            for (word, count) in learned { engine.personal[word, default: 0] += count }
            for word in kept { engine.fixes[word] = word }
            predictions = index
            ready()
        }
    }

    func save() {
        loading?.cancel()
        loading = nil
        guard canLearn(), !learned.isEmpty || !kept.isEmpty else { return }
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
    func wordEnded(proxy: UITextDocumentProxy, current: KeyboardContext, separator: String) -> String {
        lastFix = nil
        let before = current.before
        guard loading == nil, let (typed, punctuation) = Self.lastWord(before),
              isAllowed(in: proxy, following: current.following) else {
            proxy.insertText(separator)
            return before + separator
        }
        let prefix = String(before.dropLast(typed.count + punctuation.count).suffix(96))
        let correction = engine.correction(for: typed) { [self] word in
            let preferred = WordPredictions.preferredLanguage(before: prefix)
            let range = NSRange(word.startIndex..., in: word)
            var result = AutoCorrect.Guesses()
            for language in languages {
                let suggestions = checker.guesses(forWordRange: range, in: word, language: language) ?? []
                result.add(suggestions, preferredLanguage: preferred.map { language.hasPrefix($0) } ?? false)
            }
            return result
        }
        if let corrected = correction, corrected != typed {
            let removedCount = typed.count + punctuation.count
            let after = String(before.dropLast(removedCount)) + corrected + punctuation + separator
            let context = KeyboardContext(document: current.document, before: after, following: current.following)
            let edit = KeyboardEdit(replacing: typed + punctuation, with: corrected + punctuation + separator)
            edit.apply(to: proxy)
            lastFix = Fix(typed: typed, corrected: corrected, context: context, made: Date(),
                          started: before, deleted: edit.deletes, tail: punctuation + separator)
            return after
        }
        proxy.insertText(separator)
        learn(typed, by: 1)
        return before + separator
    }

    /// Delete right after a fix, at the same spot: puts the typed word back (with its
    /// punctuation, without the separator) and remembers that the user meant it. Returns false
    /// when there was nothing to undo.
    func undoIfJustFixed(proxy: UITextDocumentProxy) -> Bool {
        guard let fix = lastFix else { return false }
        lastFix = nil
        let current = KeyboardContext(proxy)
        guard fix.context.matches(current), current.before.hasSuffix(fix.corrected + fix.tail),
              Date().timeIntervalSince(fix.made) < Self.undoWindow, (proxy.selectedText ?? "").isEmpty else { return false }
        KeyboardEdit(replacing: fix.corrected + fix.tail, with: fix.typed + fix.tail.dropLast()).apply(to: proxy)
        let word = fix.typed.lowercased()
        learn(fix.typed, by: AutoCorrect.knownCount)
        engine.fixes[word] = word
        if canLearn() { kept.insert(word) }
        return true
    }

    func otherKey() { lastFix = nil }

    func cursorMoved(in proxy: UITextDocumentProxy) {
        guard let fix = lastFix else { return }
        if !fix.context.acceptsUpdate(document: proxy.documentIdentifier, before: proxy.documentContextBeforeInput,
                                      started: fix.started, removedCount: fix.deleted) {
            lastFix = nil
        }
    }

    /// Undo works this long after a fix, like Apple's.
    static let undoWindow: TimeInterval = 15

    // MARK: - Helpers

    private func learn(_ typed: String, by count: Int) {
        let word = typed.lowercased()
        guard word.count >= 2, word.allSatisfy({ AutoCorrect.position[$0] != nil }) else { return }
        if canLearn() { learned[word, default: 0] += count }
        engine.personal[word, default: 0] += count
    }

    /// No fixing in fields that ask for none, or for addresses, links and codes; never with a
    /// selection or with the cursor inside a word.
    func isAllowed(in proxy: UITextDocumentProxy, following: String? = nil) -> Bool {
        if proxy.isSecureTextEntry == true { return false }
        if !(proxy.selectedText ?? "").isEmpty { return false }
        if let next = (following ?? proxy.documentContextAfterInput)?.first, next.isLetter || next.isNumber { return false }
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

    private func isDictionaryWord(_ word: String) -> Bool {
        languages.contains { isWord(word, language: $0) }
    }

    private func isWord(_ word: String, language: String) -> Bool {
        let key = language + ":" + word
        if let known = cache[key] { return known }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let known = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0,
                                                    wrap: false, language: language).location == NSNotFound
        if cache.count > 5_000 { cache.removeAll() }
        cache[key] = known
        return known
    }
}

extension KeyboardEdit {
    @MainActor
    func apply(to proxy: UITextDocumentProxy) {
        for _ in 0..<deletes { proxy.deleteBackward() }
        if !insertion.isEmpty { proxy.insertText(insertion) }
    }
}

extension KeyboardContext {
    @MainActor
    init(_ proxy: UITextDocumentProxy) {
        self.init(document: proxy.documentIdentifier, before: proxy.documentContextBeforeInput ?? "",
                  following: proxy.documentContextAfterInput ?? "")
    }
}
