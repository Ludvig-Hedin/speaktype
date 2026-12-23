import SwiftUI
import UIKit

/// Typing on the Hum keyboard, the way Apple's keyboard behaves: one-shot shift, caps lock on
/// a double tap, capitals at the start of a sentence, a full stop on a double space, and the
/// number and symbol pages.
@MainActor
final class Typing: ObservableObject {
    enum Shift { case off, once, locked }
    typealias Page = KeyLayout.Page

    /// The return key says what it does in this field, like Apple's.
    struct ReturnKey: Equatable {
        var symbol = "return"
        var label = "Return"
        var isBlue = false
        var isEnabled = true
    }

    @Published private(set) var shift: Shift = .off
    @Published private(set) var page: Page = .letters

    private weak var controller: UIInputViewController?
    lazy var keyPreview = KeyPreview()
    /// The keys on screen; typed keys that are still held are finished before anything else.
    weak var keys: KeyPlaneView?
    private var manualShift: KeyboardContext?
    private var shiftHeld = false
    private var shiftTurnedOn = false
    private var shiftJustLocked = false
    func flushPendingKey() { keys?.flush() }

    var field: UUID? { proxy?.documentIdentifier }

    /// Words can be swiped where they can be corrected, at the start of a word.
    var canSwipe: Bool {
        guard search == nil, let proxy, corrector.isAllowed(in: proxy) else { return false }
        return PredictionInput.prefix(in: proxy.documentContextBeforeInput ?? "") != nil
    }

    private(set) var returnKey = ReturnKey()

    /// Reads what the field asks for. Called when the field or its text changes.
    func fieldChanged() {
        guard let proxy else { return }
        var key = ReturnKey()
        switch proxy.returnKeyType ?? .default {
        case .go, .route: key = ReturnKey(symbol: "arrow.right", label: "Go", isBlue: true)
        case .search, .google, .yahoo: key = ReturnKey(symbol: "magnifyingglass", label: "Search", isBlue: true)
        case .send: key = ReturnKey(symbol: "arrow.up", label: "Send", isBlue: true)
        case .next, .continue: key = ReturnKey(symbol: "chevron.right", label: "Next")
        case .done, .join: key = ReturnKey(symbol: "checkmark", label: "Done", isBlue: true)
        default: break
        }
        // `hasText` lags behind the keyboard's own edits; the text around the cursor doesn't.
        if proxy.enablesReturnKeyAutomatically == true, (proxy.documentContextBeforeInput ?? "").isEmpty,
           (proxy.documentContextAfterInput ?? "").isEmpty, (proxy.selectedText ?? "").isEmpty { key.isEnabled = false }
        if key != returnKey { returnKey = key }
        let allowed = corrector.fieldAllows(proxy)
        if !isPreview, showPredictions != allowed { showPredictions = allowed }
        if field != lastField {
            lastField = field
            // Caps lock belongs to the field it was turned on in.
            if !shiftHeld { shift = .off }
            // Number fields open on the numbers; every other field on the letters.
            switch proxy.keyboardType ?? .default {
            case .numberPad, .decimalPad, .asciiCapableNumberPad, .numbersAndPunctuation, .phonePad: page = .numbers
            default: if page != .letters { page = .letters }
            }
        }
        keys?.sync()
    }
    private var lastField: UUID?

    private var refresh: Task<Void, Never>?
    func hostChanged() {
        guard refresh == nil else { return }
        // iOS reports text and selection separately, often for every intermediate delete.
        // Validate edits synchronously, but read the new state once after that burst.
        refresh = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            refresh = nil
            updateAutoCapital()
        }
    }

    func moveCursor(by offset: Int) {
        guard offset != 0, search == nil, let proxy else { return }
        corrector.otherKey()
        lastShiftTap = nil
        lastSpace = nil
        generatedSpace = nil
        swipeResult = nil
        cancelLookup()
        proposal = nil
        proxy.adjustTextPosition(byCharacterOffset: offset)
        hostChanged()
    }
    private var lastShiftTap: Date?
    /// When the last space was typed, and the text before the cursor right after it, so a
    /// double space only makes a full stop at that same spot.
    private var lastSpace: (at: Date, context: KeyboardContext)?
    /// Autocorrect: fixes slips of the finger when a word ends.
    let corrector = Corrector()

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    var surface: UIView? { controller?.viewIfLoaded }
    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var isUpper: Bool { shift != .off }

    func endEditing() {
        keys?.stop()
        manualShift = nil
        shiftHeld = false
        shift = .off
        keyPreview.dismiss(after: 0)
        refresh?.cancel()
        refresh = nil
        panel = nil
        generatedSpace = nil
        search = nil
        cancelLookup()
        proposal = nil
        swipeResult = nil
        lastSpace = nil
        corrector.otherKey()
        corrector.save()
    }

    // MARK: - Emoji and search

    enum Panel: String, CaseIterable { case emoji = "Emoji", me = "Me", retro = "Retro" }
    @Published var panel: Panel?
    @Published private(set) var showPredictions = true
    @Published private(set) var search: String?
    @Published private(set) var recent: [String] = []
    struct Suggestion: Hashable {
        /// `typed` keeps the word as written; `fix` is what the space bar will make of it.
        enum Role { case word, typed, fix }
        let text: String
        var role = Role.word
    }
    final class Suggestions: ObservableObject {
        @Published var items: [Suggestion] = []
    }
    let suggestions = Suggestions()
    /// Set just before `proposal` when its first two words are the typed word and its correction.
    private var proposalFix: String?
    private var proposal: PredictionInput? {
        didSet {
            let fix = proposalFix
            let items = (proposal?.words ?? []).enumerated().map { index, word in
                Suggestion(text: word, role: fix == nil || index > 1 ? .word : (index == 0 ? .typed : .fix))
            }
            if suggestions.items != items { suggestions.items = items }
        }
    }
    private var lastQuery: KeyboardContext?
    private var lookup: Task<Void, Never>?

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        lastQuery = nil
    }
    private var swipeResult: PredictionInput?

    private var generatedSpace: PredictionInput?

    private var isPreview: Bool { SnapshotMode.active }

    func toggleEmoji() {
        flushPendingKey()
        corrector.otherKey()
        lastShiftTap = nil
        lastSpace = nil
        swipeResult = nil
        cancelLookup()
        generatedSpace = nil
        if panel == nil {
            if !isPreview { recent = UserDefaults.standard.stringArray(forKey: "recentEmoji") ?? [] }
            panel = .emoji
        } else {
            panel = nil
            page = .letters
            search = nil
            updateAutoCapital()
        }
    }

    func stopSearch() { search = nil }

    func searchEmoji() {
        search = ""
        page = .letters
        shift = .off
    }

    func chooseEmoji(_ emoji: String) {
        guard let proxy else { return }
        click()
        corrector.otherKey()
        proxy.insertText(emoji)
        if !isPreview {
            let saved = EmojiCatalog.recording(emoji, in: UserDefaults.standard.stringArray(forKey: "recentEmoji") ?? [])
            UserDefaults.standard.set(saved, forKey: "recentEmoji")
        }
        // Don't move the other emoji under the user's finger during a sequence of taps.
        search = nil
    }

    // MARK: - Predictions and swipe writing

    func refreshSuggestions(force: Bool = false, snapshot: KeyboardContext? = nil) {
        guard !isPreview, panel == nil, let proxy else { return }
        // The bar stays while the cursor visits a word or text is selected, so the keys never jump.
        guard corrector.isAllowed(in: proxy, following: snapshot?.following) else {
            cancelLookup(); proposalFix = nil; proposal = nil; swipeResult = nil; generatedSpace = nil
            return
        }
        let context = snapshot ?? KeyboardContext(proxy)
        if let proposal, proposal.context.document != context.document { self.proposal = nil }
        if let space = generatedSpace, !space.matches(context), !space.pending(context) { generatedSpace = nil }
        if let result = swipeResult, result.matches(context) || result.pending(context) {
            proposalFix = nil
            proposal = result
            return
        }
        swipeResult = nil
        if !force, let previous = lastQuery, previous.document == context.document,
           previous.before == context.before, previous.following == context.following { return }
        cancelLookup()
        lastQuery = context
        guard let prefix = PredictionInput.prefix(in: context.before) else { proposal = nil; return }
        let engine = corrector.predictions
        let rules = corrector.rules
        let tail = String(context.before.suffix(120))
        // Proxy callbacks often repeat the same edit. Only publish the latest result
        // in the original document. Never pass the proxy or the whole field to a worker.
        lookup = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> ([String], Corrector.Answer?) in
                // Fast typing outruns this; skip words nobody waits for any more.
                guard !Task.isCancelled else { return ([], nil) }
                let words = engine.suggestions(before: tail)
                guard prefix.count >= 1, !Task.isCancelled else { return (words, nil) }
                return (words, rules.answer(for: prefix, before: String(tail.dropLast(prefix.count))))
            }
            let (words, fix) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            guard panel == nil, let proxy = self.proxy, proxy.documentIdentifier == context.document,
                  corrector.isAllowed(in: proxy), context.matches(KeyboardContext(proxy)) else {
                lastQuery = nil
                proposal = nil
                return
            }
            // Ready before the space bar needs it.
            if let fix { corrector.remember(fix) }
            var shown = words
            proposalFix = nil
            if let fixed = fix?.correction, fixed != prefix {
                proposalFix = fixed
                shown = [prefix, fixed] + words.filter { $0.lowercased() != fixed.lowercased() }.prefix(1)
            }
            proposal = shown.isEmpty ? nil : PredictionInput(context: context, replacing: prefix, words: shown)
        }
    }

    func display(_ item: Suggestion) -> String {
        item.role == .typed ? "”\(item.text)”" : display(item.text)
    }

    func display(_ word: String) -> String {
        switch shift {
        case .locked: return word.uppercased()
        case .once: return word.prefix(1).uppercased() + word.dropFirst()
        case .off: return word
        }
    }

    func accept(_ item: Suggestion) {
        flushPendingKey()
        let word = item.text
        guard let proxy, let proposal, proposal.words.contains(word), corrector.isAllowed(in: proxy),
              proposal.matches(KeyboardContext(proxy)) else { refreshSuggestions(); return }
        click()
        corrector.otherKey()
        // Choosing the word as typed means it is right: never correct it again.
        if item.role == .typed { corrector.keep(word) }
        let insertion = proposal.inserting(item.role == .typed ? word : display(word), swipe: swipeResult != nil)
        swipeResult = nil
        lastSpace = nil
        KeyboardEdit(replacing: proposal.replacing, with: insertion).apply(to: proxy)
        generatedSpace = insertion.hasSuffix(" ") ? proposal.afterInserting(insertion, choices: []) : nil
        if shift == .once { shift = .off }
        refreshSuggestions()
        hostChanged()
    }

    /// Types the word a stroke over the letters means.
    func finishSwipe(_ points: [CGPoint], first: String, upper: Bool) {
        // A capital if shift was on when the stroke began, also when it was let go since.
        if upper, shift == .off { shift = .once }
        guard search == nil, let proxy, corrector.isAllowed(in: proxy) else { type(first, playSound: false); return }
        let context = KeyboardContext(proxy)
        guard PredictionInput.prefix(in: context.before) != nil else { type(first, playSound: false); return }
        let options = corrector.predictions.swipe(points: points, before: String(context.before.suffix(120))).map(display)
        guard let word = options.first else { type(first, playSound: false); return }
        cancelLookup()
        lastShiftTap = nil
        lastSpace = nil
        corrector.otherKey()
        let base = PredictionInput(context: context, replacing: "", words: [])
        let insertion = base.inserting(word, swipe: true)
        proxy.insertText(insertion)
        let result = base.afterInserting(insertion, choices: options)
        generatedSpace = insertion.hasSuffix(" ") ? result : nil
        swipeResult = result
        proposalFix = nil
        proposal = result
        if shift == .once { shift = .off }
        hostChanged()
    }

    // MARK: - Keys

    func type(_ key: String, playSound: Bool = true, literal: Bool = false) {
        if playSound { click() }
        if let query = search {
            if query.count < 48 { search?.append(key) }
            if shift == .once, !shiftHeld { shift = .off }
            return
        }
        if let space = generatedSpace, let proxy, (proxy.selectedText ?? "").isEmpty,
           space.matches(KeyboardContext(proxy)), [".", ",", "!", "?", ":", ";"].contains(key) {
            proxy.deleteBackward()
        }
        generatedSpace = nil
        swipeResult = nil
        let text = !literal && isUpper && page == .letters ? key.uppercased() : key
        // Punctuation waits: the word before it is checked at the next space or return, so
        // "jg.example@…" is never touched.
        corrector.otherKey()
        proxy?.insertText(text)
        lastSpace = nil
        // A letter in between ends a shift double tap.
        lastShiftTap = nil
        if shift == .once, !shiftHeld { shift = .off }
        // Apple goes back to letters after an apostrophe on the symbol pages.
        if page != .letters, key == "'" { page = .letters }
        hostChanged()
    }

    func space(playSound: Bool = true) {
        if search != nil { type(" ", playSound: playSound); return }
        swipeResult = nil
        let written = generatedSpace
        generatedSpace = nil
        if playSound { click() }
        defer { updateAutoCapital() }
        guard let proxy else { return }
        let current = KeyboardContext(proxy)
        // The space after a swiped or chosen word is already there.
        if let written, (proxy.selectedText ?? "").isEmpty, written.matches(current) {
            corrector.otherKey()
            lastSpace = (Date(), current)
            if page != .letters { page = .letters }
            return
        }
        let before = current.before
        // Two quick spaces after a word make a full stop, like Apple's keyboard. Only when the
        // cursor is still right after the first space; a moved cursor types a plain space.
        if let last = lastSpace, Date().timeIntervalSince(last.at) < 0.45, last.context.matches(current),
           (proxy.selectedText ?? "").isEmpty,
           before.hasSuffix(" "), let previous = before.dropLast().last,
           previous.isLetter || previous.isNumber {
            corrector.otherKey()
            proxy.deleteBackward()
            proxy.insertText(". ")
            lastSpace = nil
            return
        }
        // The text as it is after a fix, since iOS may not have caught up yet.
        let after = corrector.wordEnded(proxy: proxy, current: current, separator: " ")
        lastSpace = (Date(), KeyboardContext(document: current.document, before: after, following: current.following))
        if page != .letters { page = .letters }
    }

    func newline(playSound: Bool = true) {
        flushPendingKey()
        if search != nil { search = nil; return }
        swipeResult = nil
        generatedSpace = nil
        if playSound { click() }
        if let proxy { corrector.wordEnded(proxy: proxy, current: KeyboardContext(proxy), separator: "\n") }
        lastSpace = nil
        updateAutoCapital()
    }

    func delete(word: Bool = false, playSound: Bool = true) {
        flushPendingKey()
        if playSound { click() }
        lastSpace = nil
        defer { updateAutoCapital(); hostChanged() }
        if let text = search {
            search = String(text.dropLast())
            return
        }
        generatedSpace = nil
        if let result = swipeResult, let proxy, (proxy.selectedText ?? "").isEmpty, result.matches(KeyboardContext(proxy)) {
            swipeResult = nil
            for _ in result.replacing { proxy.deleteBackward() }
            return
        }
        swipeResult = nil
        // Right after an autocorrect fix, delete brings back what was typed.
        if let proxy, corrector.undoIfJustFixed(proxy: proxy) { return }
        guard word, let proxy, (proxy.selectedText ?? "").isEmpty else { proxy?.deleteBackward(); return }
        for _ in 0..<Self.lastWordLength(proxy.documentContextBeforeInput ?? "") { proxy.deleteBackward() }
    }

    /// The word before the cursor with the spaces after it; at least one character.
    static func lastWordLength(_ before: String) -> Int {
        let word = before.reversed().drop { $0 == " " }.prefix { !$0.isWhitespace }.count
        let spaces = before.reversed().prefix { $0 == " " }.count
        return max(1, word + spaces)
    }

    /// Shift acts when the finger lands. A capital that was already on is only turned off when
    /// the finger lifts, because holding shift while typing a letter must give a capital.
    func shiftDown() {
        let now = Date()
        shiftHeld = true
        shiftTurnedOn = false
        manualShift = proxy.map { KeyboardContext($0) }
        // A quick second tap locks capitals, also when the first tap turned off a capital
        // that the start of a sentence had switched on.
        if let last = lastShiftTap, now.timeIntervalSince(last) < 0.35, shift != .locked {
            shift = .locked
            shiftJustLocked = true
            lastShiftTap = nil
            return
        }
        lastShiftTap = now
        if shift == .off {
            shift = .once
            shiftTurnedOn = true
        }
    }

    func shiftUp(used: Bool) {
        shiftHeld = false
        if shiftJustLocked { shiftJustLocked = false; return }
        if used {
            if shift == .once { shift = .off }
            lastShiftTap = nil
            manualShift = nil
            updateAutoCapital()
        } else if !shiftTurnedOn {
            shift = .off
        }
    }

    func show(_ page: Page, playSound: Bool = true) {
        flushPendingKey()
        if playSound { click() }
        self.page = page
        if page == .letters { updateAutoCapital() }
    }

    // MARK: - Capitals

    /// Called when the cursor or the text changes, so the shift key matches the sentence.
    func updateAutoCapital() {
        if search != nil { return }
        guard let proxy else { return }
        // iOS doesn't always report the keyboard's own edits, so the return key is checked here too.
        fieldChanged()
        defer { keys?.sync() }
        let context = KeyboardContext(proxy)
        refreshSuggestions(snapshot: context)
        if shiftHeld { return }
        // A trailing selection callback from the previous tap must not undo Shift.
        if manualShift?.matches(context) == true { return }
        manualShift = nil
        guard shift != .locked else { return }
        let wanted = wantsCapital(in: proxy, before: context.before)
        if wanted, shift == .off { shift = .once }
        if !wanted, shift == .once { shift = .off }
    }

    private func wantsCapital(in proxy: UITextDocumentProxy, before: String) -> Bool {
        switch proxy.autocapitalizationType ?? .sentences {
        case .none: return false
        case .allCharacters: return true
        case .words: return before.isEmpty || before.last?.isWhitespace == true
        case .sentences: return Self.startsSentence(before)
        @unknown default: return Self.startsSentence(before)
        }
    }

    static func startsSentence(_ before: String) -> Bool {
        // Spaces and tabs only: an indented new line still starts a sentence.
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasSuffix("\n") { return true }
        guard before.last?.isWhitespace == true, let end = trimmed.last else { return false }
        return ".!?".contains(end)
    }

    #if DEBUG
    func setPreview(page: Page, shift: Shift) {
        self.page = page
        self.shift = shift
        self.panel = nil
        self.search = nil
        self.proposalFix = nil
        self.proposal = PredictionInput(context: KeyboardContext(document: UUID(), before: "", following: ""),
                                        replacing: "", words: ["Jag", "Hej", "I"])
    }
    #endif

    // MARK: - Sound

    /// Apple's key click, which follows the user's "Keyboard Clicks" setting.
    func click() { UIDevice.current.playInputClick() }
}

/// The keyboard's own view, so iOS plays the standard key click.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
