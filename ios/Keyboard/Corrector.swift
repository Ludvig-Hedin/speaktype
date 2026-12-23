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
    private let speller = Speller()
    /// Text replacements from Settings ("omw"), and names from Contacts.
    private var shortcuts: [String: String] = [:]
    private var names: [String: String] = [:]
    /// The last word looked at, answered in the background while it was typed.
    private var ready: Answer?
    /// Words typed since the list was loaded, saved when the keyboard closes.
    private var learned: [String: Int] = [:]
    private var kept: Set<String> = []

    init() {
        engine.isWord = { [speller] in speller.isWord($0) }
        engine.frequency = { Lexicon.words[$0]?.frequency }
    }

    struct Answer {
        let typed: String
        let language: String?
        let correction: String?
    }

    /// Everything needed to correct a word, copied so it can work away from the main thread.
    struct Rules {
        fileprivate let engine: AutoCorrect
        fileprivate let speller: Speller
        fileprivate let shortcuts: [String: String]
        fileprivate let names: [String: String]
        /// False until the user's own words are read, so their slang is never "corrected".
        fileprivate let isReady: Bool

        func answer(for typed: String, before: String) -> Answer {
            let language = WordPredictions.preferredLanguage(before: before)
            return Answer(typed: typed, language: language, correction: isReady ? correction(for: typed, language: language) : nil)
        }

        private func correction(for typed: String, language: String?) -> String? {
            let word = typed.lowercased()
            if engine.fixes[word] == word { return nil }
            if let full = shortcuts[word] { return full }
            if Lexicon.words[word] == nil, let name = names[word] { return typed == word ? name : nil }
            var engine = engine
            engine.language = language
            return engine.correction(for: typed) { [speller] in speller.guesses(for: $0, preferred: language) }
        }
    }

    var rules: Rules { Rules(engine: engine, speller: speller, shortcuts: shortcuts, names: names, isReady: isReady) }

    func remember(_ answer: Answer) { ready = answer }

    func use(shortcutsAndNames entries: [(String, String)]) {
        shortcuts = [:]
        names = [:]
        for (typed, text) in entries {
            let key = typed.lowercased()
            if key != text.lowercased() { shortcuts[key] = text } else if text != key { names[key] = text }
        }
        ready = nil
    }

    private var isReady = false
    /// The user's words stay in memory while iOS keeps the keyboard alive, so the next time it
    /// opens it is ready at once.
    private static var cached: (raw: [Data?], words: (personal: [String: Int], fixes: [String: String]), index: WordPredictions)?

    private func apply(_ words: (personal: [String: Int], fixes: [String: String]), _ index: WordPredictions) {
        engine.personal = words.personal
        engine.fixes = words.fixes
        // Preserve pending edits if a previous save failed.
        for (word, count) in learned { engine.personal[word, default: 0] += count }
        for word in kept { engine.fixes[word] = word }
        predictions = index
        ready = nil
        isReady = true
    }

    /// Reads the user's words (only reachable with Full Access).
    private var loading: Task<Void, Never>?
    private var canLearn: @MainActor () -> Bool = { false }

    func load(fullAccess: @escaping @MainActor () -> Bool, ready: @escaping @MainActor () -> Void) {
        loading?.cancel()
        loading = nil
        canLearn = fullAccess
        guard fullAccess() else {
            Self.cached = nil
            // Correcting starts once the word list is read, so the space bar never waits for it.
            loading = Task { [weak self] in
                await Task.detached(priority: .userInitiated) { WordPredictions.warmUp() }.value
                guard let self, !Task.isCancelled else { return }
                loading = nil
                apply(([:], [:]), WordPredictions(personal: [:]))
                ready()
            }
            return
        }
        let before = Self.cached
        if let before { apply(before.words, before.index) }
        loading = Task { [weak self] in
            let fresh = await Task.detached(priority: .userInitiated) { () -> ([Data?], (personal: [String: Int], fixes: [String: String]), WordPredictions)? in
                WordPredictions.warmUp()
                let raw = PersonalWords.raw()
                if let before, before.raw == raw { return nil }
                let words = PersonalWords.decode(raw)
                return (raw, words, WordPredictions(personal: words.personal))
            }.value
            guard let self, !Task.isCancelled else { return }
            loading = nil
            guard fullAccess() else {
                Self.cached = nil
                apply(([:], [:]), WordPredictions(personal: [:]))
                ready()
                return
            }
            if let fresh {
                Self.cached = (fresh.0, fresh.1, fresh.2)
                apply(fresh.1, fresh.2)
            }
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
        guard let (typed, punctuation) = Self.lastWord(before),
              isAllowed(in: proxy, following: current.following) else {
            proxy.insertText(separator)
            return before + separator
        }
        let prefix = String(before.dropLast(typed.count + punctuation.count).suffix(96))
        var answer = ready
        // Never read the word list here: until it is loaded, words stay as typed.
        if isReady, answer?.typed != typed || answer?.language != WordPredictions.preferredLanguage(before: prefix) {
            answer = rules.answer(for: typed, before: prefix)
        }
        ready = nil
        let correction = answer?.correction
        if let corrected = correction, corrected != typed {
            let removedCount = typed.count + punctuation.count
            let after = String(before.dropLast(removedCount)) + corrected + punctuation + separator
            let context = KeyboardContext(document: current.document, before: after, following: current.following)
            // Return goes in by itself: a chat only sends when it gets exactly that.
            let alone = separator == "\n"
            let edit = KeyboardEdit(replacing: typed + punctuation, with: corrected + punctuation + (alone ? "" : separator))
            edit.apply(to: proxy)
            if alone { proxy.insertText(separator) }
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
        keep(fix.typed)
        return true
    }

    /// The user means this word: it is never corrected again.
    func keep(_ typed: String) {
        let word = typed.lowercased()
        learn(typed, by: AutoCorrect.knownCount)
        engine.fixes[word] = word
        if canLearn() { kept.insert(word) }
        ready = nil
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
        if !(proxy.selectedText ?? "").isEmpty { return false }
        if let next = (following ?? proxy.documentContextAfterInput)?.first, next.isLetter || next.isNumber { return false }
        return fieldAllows(proxy)
    }

    /// Whether this kind of field wants suggestions at all, wherever the cursor is.
    func fieldAllows(_ proxy: UITextDocumentProxy) -> Bool {
        if proxy.isSecureTextEntry == true { return false }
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
           "@#/_.-:\\'’".contains(previous) || previous.isNumber { return nil }
        return (word, punctuation)
    }
}

/// The system dictionaries. One word at a time, on its own queue, so the background lookup and
/// the space bar can share them.
final class Speller: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hum.speller", qos: .userInteractive)
    private let checker = UITextChecker()
    private let languages: [String]
    private var cache: [String: Bool] = [:]
    private var guessed: [String: AutoCorrect.Guesses] = [:]

    init() {
        let available = UITextChecker.availableLanguages
        languages = ["sv", "en"].compactMap { prefix in
            available.first { $0 == prefix } ?? available.first { $0.hasPrefix(prefix + "_") || $0.hasPrefix(prefix + "-") }
        }
    }

    func isWord(_ word: String) -> Bool {
        queue.sync {
            if let known = cache[word] { return known }
            let range = NSRange(location: 0, length: (word as NSString).length)
            let known = languages.contains { language in
                checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false,
                                              language: language).location == NSNotFound
            }
            if cache.count > 5_000 { cache.removeAll() }
            cache[word] = known
            return known
        }
    }

    func guesses(for word: String, preferred: String?) -> AutoCorrect.Guesses {
        queue.sync {
            let key = (preferred ?? "") + "|" + word
            if let known = guessed[key] { return known }
            let range = NSRange(word.startIndex..., in: word)
            var result = AutoCorrect.Guesses()
            for language in languages {
                let suggestions = checker.guesses(forWordRange: range, in: word, language: language) ?? []
                result.add(suggestions, preferredLanguage: preferred.map { language.hasPrefix($0) } ?? false)
            }
            if guessed.count > 200 { guessed.removeAll() }
            guessed[key] = result
            return result
        }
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
