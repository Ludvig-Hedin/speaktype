import CoreGraphics
import Foundation

/// What the keys do and show. The keyboard view is the real one; tests use their own.
@MainActor
protocol KeyPressHandler: AnyObject {
    /// The text field in use, so a press never lands in a field that opened meanwhile.
    var field: UUID? { get }
    var isUpper: Bool { get }
    /// Whether a word can be swiped in this field.
    var canSwipe: Bool { get }
    var canMoveCursor: Bool { get }

    func click()
    func type(_ key: String, literal: Bool)
    func space()
    func enter()
    func delete(word: Bool)
    func shiftDown()
    func shiftUp(used: Bool)
    func show(_ page: KeyLayout.Page)
    /// Emoji, microphone.
    func tap(_ kind: KeyLayout.Kind)
    func swipe(_ points: [CGPoint], first: String, upper: Bool)
    func moveCursor(by offset: Int)

    /// The press looks different now: a new key, a popup, a swipe.
    func update(_ press: KeyPresses.Press)
    /// The press is over. `quick` is how much longer its popup should stay to be seen.
    func finish(_ press: KeyPresses.Press, linger: TimeInterval)
}

/// Every finger on the keyboard. Keys act in the order the fingers came down, however they lift:
/// a new touch first types the key before it. Shift, the page keys and delete act at once.
@MainActor
final class KeyPresses {
    final class Press {
        let id: Int
        let kind: KeyLayout.Kind
        let start: CGPoint
        let began: TimeInterval
        let field: UUID?
        fileprivate(set) var last: CGPoint
        /// The character this press types, and its key; follows the finger where swiping is off.
        fileprivate(set) var key: KeyLayout.Key?
        fileprivate(set) var upper: Bool
        fileprivate(set) var options: KeyAlternatives.Row?
        fileprivate(set) var selected = 0
        /// The finger's path over the letters, in key widths.
        fileprivate(set) var trace: [CGPoint] = []
        fileprivate(set) var isSwiping = false
        fileprivate(set) var drag: CursorDrag?
        /// Already typed (another finger came down); the lift does nothing.
        fileprivate(set) var isSpent = false
        /// Shift or a page key that was held while another key was typed.
        fileprivate var used = false
        fileprivate let page: KeyLayout.Page
        fileprivate let canSwipe: Bool
        fileprivate var repeats = 0

        var isMovingCursor: Bool { drag?.isMoving == true }
        var character: String? {
            guard case .character(let text)? = key?.kind else { return nil }
            return text
        }

        fileprivate init(id: Int, key: KeyLayout.Key, point: CGPoint, time: TimeInterval, field: UUID?, upper: Bool, page: KeyLayout.Page,
                         canSwipe: Bool) {
            self.id = id
            kind = key.kind
            start = point
            last = point
            began = time
            self.field = field
            self.upper = upper
            self.page = page
            self.canSwipe = canSwipe
            if case .character = key.kind { self.key = key }
        }
    }

    var layout: KeyLayout
    weak var handler: KeyPressHandler?
    private(set) var active: [Press] = []

    init(layout: KeyLayout) { self.layout = layout }

    // MARK: - Fingers

    /// Returns when `hold` should be called if the finger is still down.
    @discardableResult
    func began(_ id: Int, at point: CGPoint, time: TimeInterval) -> TimeInterval? {
        guard let handler else { return nil }
        cancelled(id)
        // Another finger stops a held delete, or it would eat the new letter.
        for press in active where press.kind == .delete && !press.isSpent {
            press.isSpent = true
            handler.finish(press, linger: 0)
        }
        commitPending(time: time)
        let key = layout.keys[layout.index(at: point)]
        let press = Press(id: id, key: key, point: point, time: time, field: handler.field, upper: handler.isUpper, page: layout.page,
                          canSwipe: key.isLetter && handler.canSwipe)
        active.append(press)
        if key.kind != .globe { handler.click() }
        var wait: TimeInterval?
        switch key.kind {
        case .character(let text):
            if key.isLetter { press.trace = [layout.letterPoint(point)] }
            if KeyAlternatives.supportsHold(text) { wait = 0.35 }
        case .space:
            press.drag = CursorDrag(at: point)
            if handler.canMoveCursor { wait = 0.35 }
        case .delete:
            handler.delete(word: false)
            wait = 0.45
        case .shift:
            handler.shiftDown()
        case .page(let page):
            handler.show(page)
        case .enter, .emoji, .mic, .globe:
            break
        }
        handler.update(press)
        return wait
    }

    func moved(_ id: Int, to point: CGPoint) {
        guard let handler, let press = active.first(where: { $0.id == id }), !press.isSpent else { return }
        press.last = point
        let distance = hypot(point.x - press.start.x, point.y - press.start.y)
        switch press.kind {
        case .character:
            if let options = press.options {
                let index = options.selection(at: point.x, from: press.start.x)
                if index != press.selected {
                    press.selected = index
                    handler.update(press)
                }
            } else if press.canSwipe {
                append(point, to: press)
                if press.isSwiping {
                    handler.update(press)
                } else if distance > layout.unit, layout.keys[layout.index(at: point)] != press.key {
                    press.isSwiping = true
                    handler.update(press)
                }
            } else if distance > 8 {
                // Slide to the right key before lifting.
                follow(press, to: point)
            }
        case .shift, .page:
            // Slide from shift to a letter, or from 123 to a sign, in one movement.
            if distance > layout.unit * 0.5 { follow(press, to: point) }
        case .space:
            guard let offset = press.drag?.move(to: point), offset != 0 else { return }
            handler.moveCursor(by: offset)
        default:
            break
        }
    }

    /// The finger rested on its key. Returns when to call again.
    func hold(_ id: Int) -> TimeInterval? {
        guard let handler, let press = active.first(where: { $0.id == id }), !press.isSpent else { return nil }
        switch press.kind {
        case .character(let text):
            guard !press.isSwiping, press.options == nil, let key = press.key, press.character == text,
                  hypot(press.last.x - press.start.x, press.last.y - press.start.y) <= 12 else { return nil }
            let options = KeyAlternatives.Row(choices: KeyAlternatives.choices(for: text, uppercase: key.isLetter && press.upper),
                                              center: key.frame.midX, available: layout.size.width, pitch: key.frame.width)
            press.options = options
            press.selected = options.base
            handler.update(press)
            return nil
        case .space:
            if press.drag?.beginHold() == true { handler.update(press) }
            return nil
        case .delete:
            press.repeats += 1
            // Letters first, then whole words, like Apple's.
            let words = press.repeats > 20
            handler.delete(word: words)
            return words ? 0.24 : 0.09
        default:
            return nil
        }
    }

    func ended(_ id: Int, at point: CGPoint, time: TimeInterval) {
        guard let handler, let index = active.firstIndex(where: { $0.id == id }) else { return }
        moved(id, to: point)
        let press = active[index]
        if press.isSpent { remove(press); return }
        switch press.kind {
        case .character, .space, .enter:
            commit(press, time: time)
        case .shift:
            let slid = press.character
            if let slid, isCurrent(press) { handler.type(letter(slid, of: press), literal: false) }
            handler.shiftUp(used: press.used || slid != nil)
        case .page:
            let slid = press.character
            if let slid, isCurrent(press) { handler.type(letter(slid, of: press), literal: false) }
            if press.used || slid != nil { handler.show(press.page) }
        case .emoji, .mic:
            let frame = layout.keys.first { $0.kind == press.kind }?.frame ?? .zero
            if frame.insetBy(dx: -18, dy: -20).contains(press.last) {
                remove(press)
                handler.tap(press.kind)
                return
            }
        case .delete, .globe:
            break
        }
        remove(press)
    }

    /// iOS took the touch away: nothing is typed.
    func cancelled(_ id: Int) {
        guard let press = active.first(where: { $0.id == id }) else { return }
        if press.kind == .shift, !press.isSpent { handler?.shiftUp(used: true) }
        remove(press)
    }

    func cancelAll() {
        for press in active { cancelled(press.id) }
    }

    /// Types what is still held, in the order the fingers came down.
    func commitPending(time: TimeInterval) {
        for press in active where !press.isSpent {
            switch press.kind {
            case .character, .space, .enter: commit(press, time: time, lingers: false)
            default: break
            }
        }
    }

    // MARK: - What a press types

    private func isCurrent(_ press: Press) -> Bool { press.field == handler?.field }

    /// A capital if it was one when the finger landed, also when shift was let go since.
    private func letter(_ text: String, of press: Press) -> String {
        press.upper && press.key?.isLetter == true ? text.uppercased() : text
    }

    private func commit(_ press: Press, time: TimeInterval, lingers: Bool = true) {
        guard let handler, !press.isSpent else { return }
        press.isSpent = true
        // The popup of a very quick tap stays long enough to be seen.
        let linger = lingers ? max(0, 0.085 - (time - press.began)) : 0
        defer { handler.finish(press, linger: press.options == nil && !press.isSwiping ? linger : 0) }
        guard isCurrent(press) else { return }
        switch press.kind {
        case .space:
            if press.isMovingCursor { return }
            markHeld()
            handler.space()
        case .enter:
            guard let frame = layout.keys.first(where: { $0.kind == .enter })?.frame,
                  frame.insetBy(dx: -20, dy: -22).contains(press.last) else { return }
            handler.enter()
        case .character:
            guard let text = press.character else { return }
            if let options = press.options {
                markHeld()
                handler.type(options.labels[press.selected], literal: true)
                return
            }
            // Dragged up into the text: the user changed their mind.
            guard press.last.y > -layout.rowHeight * 0.8 else { return }
            let straight = hypot(press.last.x - press.start.x, press.last.y - press.start.y)
            // A fast tap that skids over to the next key is still a tap.
            let skid = straight < layout.unit * 1.7 && time - press.began < 0.11
            if press.isSwiping, !skid {
                handler.swipe(press.trace, first: text, upper: press.upper)
            } else {
                markHeld()
                handler.type(letter(text, of: press), literal: false)
            }
        default:
            break
        }
    }

    /// Shift and the page keys remember that they were held for another key.
    private func markHeld() {
        for press in active where !press.isSpent {
            switch press.kind {
            case .shift, .page: press.used = true
            default: break
            }
        }
    }

    private func follow(_ press: Press, to point: CGPoint) {
        let key = layout.keys[layout.index(at: point)]
        guard case .character = key.kind else {
            // Back on shift or 123: forget the sign. A character press keeps its last key.
            if case .character = press.kind { return }
            if press.key != nil { press.key = nil; handler?.update(press) }
            return
        }
        guard key != press.key else { return }
        press.key = key
        press.upper = handler?.isUpper == true
        handler?.update(press)
    }

    private func append(_ point: CGPoint, to press: Press) {
        let next = layout.letterPoint(point)
        if let last = press.trace.last, hypot(next.x - last.x, next.y - last.y) < 0.04 { return }
        press.trace.append(next)
        // A minute of scribbling must not grow without end.
        if press.trace.count > 600 { press.trace = stride(from: 0, to: press.trace.count, by: 2).map { press.trace[$0] } }
    }

    private func remove(_ press: Press) {
        active.removeAll { $0 === press }
        if !press.isSpent {
            press.isSpent = true
            handler?.finish(press, linger: 0)
        }
    }
}
