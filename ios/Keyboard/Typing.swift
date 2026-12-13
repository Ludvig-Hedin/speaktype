import SwiftUI
import UIKit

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
    private var lastShiftTap: Date?
    /// When the last space was typed, and the text before the cursor right after it, so a
    /// double space only makes a full stop at that same spot.
    private var lastSpace: (at: Date, context: String)?
    /// Autocorrect: fixes slips of the finger when a word ends.
    let corrector = Corrector()

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var isUpper: Bool { shift != .off }

    // MARK: - Keys

    func type(_ key: String) {
        click()
        let text = isUpper && page == .letters ? key.uppercased() : key
        if let proxy, Self.endsWord.contains(key) {
            corrector.wordEnded(proxy: proxy, separator: text)
        } else {
            corrector.otherKey()
        }
        proxy?.insertText(text)
        lastSpace = nil
        // A letter in between ends a shift double tap.
        lastShiftTap = nil
        if shift == .once { shift = .off }
        // Apple goes back to letters after an apostrophe on the symbol pages.
        if page != .letters, key == "'" { page = .letters }
        updateAutoCapital()
    }

    func space() {
        click()
        defer { updateAutoCapital() }
        let before = proxy?.documentContextBeforeInput ?? ""
        // Two quick spaces after a word make a full stop, like Apple's keyboard. Only when the
        // cursor is still right after the first space; a moved cursor types a plain space.
        if let last = lastSpace, Date().timeIntervalSince(last.at) < 0.45, Self.sameSpot(before, last.context),
           before.hasSuffix(" "), let previous = before.dropLast().last,
           previous.isLetter || previous.isNumber {
            corrector.otherKey()
            proxy?.deleteBackward()
            proxy?.insertText(". ")
            lastSpace = nil
            return
        }
        if let proxy { corrector.wordEnded(proxy: proxy, separator: " ") }
        // The text as it is after a fix, since iOS may not have caught up yet.
        let fixed = corrector.lastFix.map { String(before.dropLast($0.typed.count)) + $0.corrected } ?? before
        proxy?.insertText(" ")
        lastSpace = (Date(), fixed + " ")
        if page != .letters { page = .letters }
    }

    func newline() {
        click()
        if let proxy { corrector.wordEnded(proxy: proxy, separator: "\n") }
        proxy?.insertText("\n")
        lastSpace = nil
        updateAutoCapital()
    }

    func delete() {
        click()
        lastSpace = nil
        defer { updateAutoCapital() }
        // Right after an autocorrect fix, delete brings back what was typed.
        if let proxy, corrector.undoIfJustFixed(proxy: proxy) { return }
        proxy?.deleteBackward()
    }

    /// Keys that end a word, so autocorrect looks at it first.
    private static let endsWord: Set<String> = [".", ",", "!", "?", ":", ";"]

    func shiftTapped() {
        click()
        let now = Date()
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
        click()
        self.page = page
        if page == .letters { updateAutoCapital() }
    }

    // MARK: - Capitals

    /// Called when the cursor or the text changes, so the shift key matches the sentence.
    func updateAutoCapital() {
        guard shift != .locked else { return }
        let wanted = wantsCapital
        if wanted, shift == .off { shift = .once }
        if !wanted, shift == .once { shift = .off }
    }

    private var wantsCapital: Bool {
        guard let proxy else { return false }
        let before = proxy.documentContextBeforeInput ?? ""
        switch proxy.autocapitalizationType ?? .sentences {
        case .none: return false
        case .allCharacters: return true
        case .words: return before.isEmpty || before.last?.isWhitespace == true
        case .sentences: return Self.startsSentence(before)
        @unknown default: return Self.startsSentence(before)
        }
    }

    /// Whether the cursor is still right after the space typed last. iOS only shows the
    /// keyboard a window of the text, so in long text that window can have dropped its first
    /// characters since; the end still matches.
    static func sameSpot(_ before: String, _ afterSpace: String) -> Bool {
        if before == afterSpace { return true }
        return before.count >= 20 && afterSpace.hasSuffix(before)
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
    }
    #endif

    // MARK: - Sound

    /// Apple's key click, which follows the user's "Keyboard Clicks" setting.
    private func click() { UIDevice.current.playInputClick() }
}

/// The keyboard's own view, so iOS plays the standard key click.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
