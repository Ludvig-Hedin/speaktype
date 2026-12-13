import SwiftUI
import UIKit

@MainActor
protocol PendingKey: AnyObject {
    func commitBeforeNextKey()
}

/// Typing on the Hum keyboard, the way Apple's keyboard behaves: one-shot shift, caps lock on
/// a double tap, capitals at the start of a sentence, a full stop on a double space, and the
/// number and symbol pages.
@MainActor
final class Typing: ObservableObject {
    enum Shift { case off, once, locked }
    enum Page { case letters, numbers, symbols }

    @Published private(set) var shift: Shift = .off
    @Published private(set) var page: Page = .letters

    private weak var controller: UIInputViewController?
    // The second thumb may come down and lift before the first thumb lifts.
    lazy var keyPreview = KeyPreview()
    private var pressDocument: UUID?
    private var manualShift: KeyboardContext?
    private weak var activeKey: PendingKey?
    var pendingKey: PendingKey? {
        get {
            guard let activeKey, pressDocument == proxy?.documentIdentifier else { return nil }
            return activeKey
        }
        set {
            activeKey = newValue
            pressDocument = newValue == nil ? nil : proxy?.documentIdentifier
        }
    }
    func flushPendingKey() { pendingKey?.commitBeforeNextKey() }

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
        pendingKey = nil
        manualShift = nil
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
    final class Suggestions: ObservableObject {
        @Published var words: [String] = []
    }
    let suggestions = Suggestions()
    private var proposal: PredictionInput? {
        didSet {
            let words = proposal?.words ?? []
            if suggestions.words != words { suggestions.words = words }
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
        let allowed = corrector.isAllowed(in: proxy, following: snapshot?.following)
        if showPredictions != allowed { showPredictions = allowed }
        guard allowed else { cancelLookup(); proposal = nil; swipeResult = nil; generatedSpace = nil; return }
        let context = snapshot ?? KeyboardContext(proxy)
        if let proposal, proposal.context.document != context.document { self.proposal = nil }
        if let space = generatedSpace, !space.matches(context), !space.pending(context) { generatedSpace = nil }
        if let result = swipeResult, result.matches(context) || result.pending(context) {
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
        let tail = String(context.before.suffix(120))
        // Proxy callbacks often repeat the same edit. Only publish the latest result
        // in the original document. Never pass the proxy or the whole field to a worker.
        lookup = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let words = await Task.detached(priority: .userInitiated) {
                engine.suggestions(before: tail)
            }.value
            guard let self, !Task.isCancelled else { return }
            guard panel == nil, let proxy = self.proxy, proxy.documentIdentifier == context.document,
                  corrector.isAllowed(in: proxy), context.matches(KeyboardContext(proxy)) else {
                lastQuery = nil
                proposal = nil
                return
            }
            proposal = words.isEmpty ? nil : PredictionInput(context: context, replacing: prefix, words: words)
        }
    }

    func display(_ word: String) -> String {
        switch shift {
        case .locked: return word.uppercased()
        case .once: return word.prefix(1).uppercased() + word.dropFirst()
        case .off: return word
        }
    }

    func accept(_ word: String) {
        guard let proxy, let proposal, proposal.words.contains(word), corrector.isAllowed(in: proxy),
              proposal.matches(KeyboardContext(proxy)) else { refreshSuggestions(); return }
        click()
        corrector.otherKey()
        let insertion = proposal.inserting(display(word), swipe: swipeResult != nil)
        swipeResult = nil
        lastSpace = nil
        KeyboardEdit(replacing: proposal.replacing, with: insertion).apply(to: proxy)
        generatedSpace = insertion.hasSuffix(" ") ? proposal.afterInserting(insertion, choices: []) : nil
        if shift == .once { shift = .off }
        refreshSuggestions()
    }

    func finishTrace(_ path: LetterTrace, unit: CGFloat) {
        let start = path.start
        guard path.distance >= unit * 0.9, path.keys.count >= 2, search == nil,
              let proxy, corrector.isAllowed(in: proxy) else { type(start, playSound: false); return }
        let context = KeyboardContext(proxy)
        guard PredictionInput.prefix(in: context.before) != nil else { type(start, playSound: false); return }
        let options = corrector.predictions.swipe(keys: path.keys, before: String(context.before.suffix(120))).map(display)
        guard let word = options.first else { type(start, playSound: false); return }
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
        proposal = result
        if shift == .once { shift = .off }
    }

    // MARK: - Keys

    func type(_ key: String, playSound: Bool = true, literal: Bool = false) {
        if playSound { click() }
        if let query = search {
            if query.count < 48 { search?.append(key) }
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
        if shift == .once { shift = .off }
        // Apple goes back to letters after an apostrophe on the symbol pages.
        if page != .letters, key == "'" { page = .letters }
        hostChanged()
    }

    func space(playSound: Bool = true) {
        if search != nil { type(" ", playSound: playSound); return }
        swipeResult = nil
        generatedSpace = nil
        if playSound { click() }
        defer { updateAutoCapital() }
        guard let proxy else { return }
        let current = KeyboardContext(proxy)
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

    func newline() {
        flushPendingKey()
        if search != nil { search = nil; return }
        swipeResult = nil
        generatedSpace = nil
        click()
        if let proxy { corrector.wordEnded(proxy: proxy, current: KeyboardContext(proxy), separator: "\n") }
        lastSpace = nil
        updateAutoCapital()
    }

    func delete() {
        flushPendingKey()
        click()
        lastSpace = nil
        defer { updateAutoCapital() }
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
        proxy?.deleteBackward()
    }

    func shiftTapped() {
        flushPendingKey()
        click()
        let now = Date()
        manualShift = proxy.map { KeyboardContext($0) }
        defer { lastShiftTap = now }
        // A quick second tap locks capitals, also when the first tap turned off a capital
        // that the start of a sentence had switched on.
        if let last = lastShiftTap, now.timeIntervalSince(last) < 0.35, shift != .locked {
            shift = .locked
            return
        }
        shift = shift == .off ? .once : .off
    }

    func show(_ page: Page) {
        flushPendingKey()
        click()
        self.page = page
        if page == .letters { updateAutoCapital() }
    }

    // MARK: - Capitals

    /// Called when the cursor or the text changes, so the shift key matches the sentence.
    func updateAutoCapital() {
        if search != nil { return }
        guard let proxy else { return }
        let context = KeyboardContext(proxy)
        refreshSuggestions(snapshot: context)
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
