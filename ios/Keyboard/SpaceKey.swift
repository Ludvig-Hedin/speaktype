import SwiftUI
import UIKit

struct SpaceKey: View {
    let typing: Typing
    @State private var pressed = false

    var body: some View {
        KeyFace(pressed: pressed) { Text("").font(.system(size: 22.5)) }
            .overlay(SpaceTouch(typing: typing, pressed: $pressed))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Space")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { typing.space() }
    }
}

private struct SpaceTouch: UIViewRepresentable {
    let typing: Typing
    @Binding var pressed: Bool

    func makeUIView(context: Context) -> Tracker { Tracker() }

    func updateUIView(_ view: Tracker, context: Context) {
        view.typing = typing
        view.pressed = $pressed
    }

    final class Tracker: UIView, PendingKey {
        weak var typing: Typing?
        var pressed: Binding<Bool>?
        private var drag: CursorDrag?
        private var inside = false
        private var hold: Task<Void, Never>?
        private lazy var feedback = UISelectionFeedbackGenerator(view: self)

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first, let typing else { return }
            typing.flushPendingKey()
            typing.pendingKey = self
            typing.click()
            inside = true
            pressed?.wrappedValue = true
            drag = CursorDrag(at: touch.location(in: nil))
            // Emoji search edits its own query and must never move the host's cursor.
            guard typing.search == nil else { return }
            hold = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self, self.typing?.pendingKey === self, self.drag?.beginHold() == true else { return }
                feedback.selectionChanged()
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let touch = touches.first { move(touch) }
        }

        private func move(_ touch: UITouch) {
            guard typing?.pendingKey === self else { cancel(); return }
            inside = bounds.insetBy(dx: -18, dy: -22).contains(touch.location(in: self))
            guard let delta = drag?.move(to: touch.location(in: nil)), delta != 0 else { return }
            typing?.moveCursor(by: delta)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first, drag != nil else { cancel(); return }
            move(touch)
            commitBeforeNextKey()
        }

        func commitBeforeNextKey() {
            let insert = typing?.pendingKey === self && drag?.isMoving == false && inside
            cancel()
            if insert { typing?.space(playSound: false) }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancel() }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil { cancel() }
        }

        private func cancel() {
            guard drag != nil else { return }
            if typing?.pendingKey === self { typing?.pendingKey = nil }
            hold?.cancel()
            hold = nil
            drag = nil
            pressed?.wrappedValue = false
        }
    }
}
