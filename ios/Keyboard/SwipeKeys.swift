import SwiftUI
import UIKit

/// Touch feedback belongs to the individual finger, never to the keyboard's observable model.
struct CharacterTouchKey: View {
    let key: String
    let label: String
    let typing: Typing
    let isLetter: Bool

    var body: some View {
        KeyFace(pressed: false) { Text(label).font(.system(size: 22.5)).offset(y: -1) }
            .overlay(KeyTouch(key: key, label: label, typing: typing, isLetter: isLetter))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { typing.type(key) }
            .accessibilityActions {
                ForEach(KeyAlternatives.choices(for: key, uppercase: label != key).dropFirst(), id: \.self) { alternative in
                    Button(alternative) { typing.type(alternative, literal: true) }
                }
            }
    }
}

private struct KeyTouch: UIViewRepresentable {
    let key: String
    let label: String
    let typing: Typing
    let isLetter: Bool

    func makeUIView(context: Context) -> KeyTouchView { KeyTouchView() }

    func updateUIView(_ view: KeyTouchView, context: Context) {
        view.key = key
        view.label = label
        view.typing = typing
        view.isLetter = isLetter
    }
}

final class KeyTouchView: UIView {
    var key = ""
    var label = ""
    weak var typing: Typing?
    var isLetter = false
    private weak var surface: UIView?
    private var start = CGPoint.zero
    private var startTime: TimeInterval = 0
    private var trace: LetterTrace?
    private var offset = CGPoint.zero
    private var row: KeyAlternatives.Row?
    private var selected = 0
    private var hold: Task<Void, Never>?
    private var preview: KeyPreview?
    private var trail: CAShapeLayer?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let typing, let surface = typing.surface else { return }
        self.surface = surface
        start = touch.location(in: surface)
        startTime = touch.timestamp
        typing.click()
        let frame = convert(bounds, to: surface)
        if isLetter, let position = key.first.flatMap({ AutoCorrect.position[$0] }) {
            offset = CGPoint(x: frame.minX - position.x * bounds.width,
                             y: frame.minY - position.y * KeyboardView.rowHeight)
            trace = LetterTrace(start: key, keys: key)
            append(start)
        }
        let preview = KeyPreview()
        self.preview = preview
        surface.addSubview(preview)
        preview.show(label: label, key: frame)
        let choices = KeyAlternatives.choices(for: key, uppercase: label != key)
        guard choices.count > 1 else { return }
        hold = Task { [weak self, weak surface] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, trail == nil, let surface else { return }
            let options = KeyAlternatives.Row(choices: choices, center: frame.midX,
                                               available: surface.bounds.width, pitch: frame.width)
            row = options
            selected = options.base
            preview.show(options: options, key: frame)
        }
    }

    private func append(_ point: CGPoint) {
        trace?.add(CGPoint(x: point.x - offset.x, y: point.y - offset.y), unit: bounds.width)
    }

    private func move(to point: CGPoint) {
        guard let surface else { return }
        if let row {
            let index = row.selection(at: point.x, from: start.x)
            if selected != index {
                selected = index
                preview?.select(index)
            }
            return
        }
        let distance = hypot(point.x - start.x, point.y - start.y)
        if distance > 12 { hold?.cancel() }
        guard trace != nil else { return }
        append(point)
        guard trail != nil || distance > bounds.width * 0.65 else { return }
        if trail == nil {
            preview?.removeFromSuperview()
            let line = CAShapeLayer()
            line.strokeColor = UIColor.systemBlue.withAlphaComponent(0.52).cgColor
            line.fillColor = nil
            line.lineWidth = 7
            line.lineCap = .round
            line.lineJoin = .round
            line.frame = surface.bounds
            surface.layer.addSublayer(line)
            trail = line
        }
        if let points = trace?.points {
            let path = CGMutablePath()
            path.addLines(between: points, transform: CGAffineTransform(translationX: offset.x, y: offset.y))
            trail?.path = path
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let surface else { return }
        move(to: touch.location(in: surface))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let surface else { clear(); return }
        let point = touch.location(in: surface)
        move(to: point)
        let option = row?.labels[selected]
        let path = trail == nil ? nil : trace
        let tap = bounds.insetBy(dx: -18, dy: -22).contains(touch.location(in: self))
        let unit = bounds.width
        let inside = surface.bounds.insetBy(dx: -16, dy: -20).contains(point)
        let delay = max(0, 0.085 - (touch.timestamp - startTime))
        clear(after: tap && option == nil && path == nil ? delay : 0)
        guard inside else { return }
        if let option {
            typing?.type(option, playSound: false, literal: true)
        } else if let path {
            typing?.finishTrace(path, unit: unit)
        } else if tap {
            typing?.type(key, playSound: false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { clear() }
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { clear() }
    }

    private func clear(after delay: TimeInterval = 0) {
        surface = nil
        hold?.cancel()
        hold = nil
        row = nil
        trace = nil
        trail?.removeFromSuperlayer()
        trail = nil
        if let preview, delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { preview.removeFromSuperview() }
        } else {
            preview?.removeFromSuperview()
        }
        preview = nil
    }
}

struct LetterTrace {
    var start: String
    var keys: String
    var points: [CGPoint] = []
    var distance: CGFloat = 0

    @MainActor mutating func add(_ point: CGPoint, unit: CGFloat) {
        guard unit > 0 else { return }
        if let last = points.last {
            distance += hypot(point.x - last.x, point.y - last.y)
        }
        if points.count == 64 { points.removeFirst() }
        points.append(point)
        let row = Int(floor(point.y / KeyboardView.rowHeight))
        let column = Int(floor(point.x / unit)) - (row == 2 ? 2 : 0)
        guard KeyboardView.letters.indices.contains(row), KeyboardView.letters[row].indices.contains(column) else { return }
        let letter = KeyboardView.letters[row][column]
        if keys.count < 64 && !keys.hasSuffix(letter) { keys += letter }
    }
}
