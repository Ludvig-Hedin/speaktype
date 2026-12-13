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
    private var lastSpace: Date?

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var isUpper: Bool { shift != .off }

    // MARK: - Keys

    func type(_ key: String) {
        click()
        let text = isUpper && page == .letters ? key.uppercased() : key
        proxy?.insertText(text)
        lastSpace = nil
        if shift == .once { shift = .off }
        // Apple goes back to letters after an apostrophe on the symbol pages.
        if page != .letters, key == "'" { page = .letters }
        updateAutoCapital()
    }

    func space() {
        click()
        defer { updateAutoCapital() }
        let before = proxy?.documentContextBeforeInput ?? ""
        // Two quick spaces after a word make a full stop, like Apple's keyboard.
        if let last = lastSpace, Date().timeIntervalSince(last) < 0.45, before.hasSuffix(" "),
           let previous = before.dropLast().last, previous.isLetter || previous.isNumber {
            proxy?.deleteBackward()
            proxy?.insertText(". ")
            lastSpace = nil
            return
        }
        proxy?.insertText(" ")
        lastSpace = Date()
        if page != .letters { page = .letters }
    }

    func newline() {
        click()
        proxy?.insertText("\n")
        lastSpace = nil
        updateAutoCapital()
    }

    func delete() {
        click()
        proxy?.deleteBackward()
        lastSpace = nil
        updateAutoCapital()
    }

    func shiftTapped() {
        click()
        let now = Date()
        defer { lastShiftTap = now }
        if let last = lastShiftTap, now.timeIntervalSince(last) < 0.35, shift == .once {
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

    static func startsSentence(_ before: String) -> Bool {
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || before.hasSuffix("\n") { return true }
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
