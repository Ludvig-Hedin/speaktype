import SwiftUI
import UIKit

/// The keys, drawn and touched as one surface. SwiftUI only decides where they go.
struct KeyPlane: UIViewRepresentable {
    let model: KeyboardModel
    let typing: Typing
    let rowHeight: CGFloat
    // Named here so SwiftUI updates the keys when they change.
    let micIsLive: Bool
    let searching: Bool
    let page: KeyLayout.Page
    let shift: Typing.Shift

    func makeUIView(context: Context) -> KeyPlaneView { KeyPlaneView(model: model, typing: typing, rowHeight: rowHeight) }

    func updateUIView(_ view: KeyPlaneView, context: Context) {
        view.rowHeight = rowHeight
        view.sync()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KeyPlaneView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleUIView(_ view: KeyPlaneView, coordinator: ()) { view.stop() }
}

final class KeyPlaneView: UIView, KeyPressHandler {
    /// Everything the keys show. They are redrawn only when this changes.
    private struct Look: Equatable {
        var layout: KeyLayout
        var isUpper: Bool
        var shift: Typing.Shift
        var micIsLive: Bool
        var searching: Bool
        var enter: Typing.ReturnKey
    }

    var rowHeight: CGFloat
    private let model: KeyboardModel
    private let typing: Typing
    private let presses: KeyPresses
    private var look: Look?
    private var caps: [KeyCap] = []
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextID = 0
    private var holds: [Int: DispatchWorkItem] = [:]
    private var popupPress: Int?
    private var popupOptions = false
    private var trail: CAShapeLayer?
    private lazy var selection = UISelectionFeedbackGenerator(view: self)

    init(model: KeyboardModel, typing: Typing, rowHeight: CGFloat) {
        self.model = model
        self.typing = typing
        self.rowHeight = rowHeight
        presses = KeyPresses(layout: KeyLayout(page: typing.page, width: 0, rowHeight: rowHeight))
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        presses.handler = self
        typing.keys = self
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Drawing

    /// Redraws the keys that changed. Called at once after every key, so nothing waits for SwiftUI.
    func sync() {
        guard bounds.width > 0 else { return }
        let layout = KeyLayout(page: typing.page, width: bounds.width, rowHeight: rowHeight,
                               numberRow: typing.search == nil, globe: model.showsGlobe)
        let new = Look(layout: layout, isUpper: typing.isUpper, shift: typing.shift, micIsLive: model.micIsLive,
                       searching: typing.search != nil, enter: typing.returnKey)
        guard new != look else { return }
        let old = look
        look = new
        presses.layout = layout
        UIView.performWithoutAnimation {
            if old?.layout != layout {
                while caps.count < layout.keys.count {
                    let cap = KeyCap()
                    addSubview(cap)
                    caps.append(cap)
                }
                for (index, cap) in caps.enumerated() {
                    cap.isHidden = index >= layout.keys.count
                    if index < layout.keys.count { cap.frame = layout.keys[index].frame }
                }
            }
            for (index, key) in layout.keys.enumerated() { draw(key, on: caps[index], look: new) }
            highlight()
        }
    }

    private func draw(_ key: KeyLayout.Key, on cap: KeyCap, look: Look) {
        cap.blue = false
        cap.isDimmed = false
        cap.alpha = 1
        cap.accessibilityCustomActions = nil
        switch key.kind {
        case .character(let text):
            let label = key.isLetter && look.isUpper ? text.uppercased() : text
            cap.show(text: label, size: 22.5, y: -1)
            cap.accessibilityLabel = text == "." ? "Full stop" : (text == "@" ? "At" : label)
            cap.activate = { [weak typing] in typing?.type(text) }
            cap.accessibilityCustomActions = KeyAlternatives.choices(for: text, uppercase: key.isLetter && look.isUpper)
                .dropFirst().map { option in
                    UIAccessibilityCustomAction(name: option) { [weak typing] _ in
                        typing?.type(option, literal: true)
                        return true
                    }
                }
        case .shift:
            let symbol = look.shift == .off ? "shift" : (look.shift == .once ? "shift.fill" : "capslock.fill")
            cap.show(symbol: symbol, size: 19, weight: .medium)
            cap.accessibilityLabel = look.shift == .locked ? "Caps Lock" : "Shift"
            cap.activate = { [weak typing] in typing?.shiftDown(); typing?.shiftUp(used: false) }
        case .page(let page):
            let small = page == .symbols || (page == .numbers && look.layout.page == .symbols)
            cap.show(text: page == .letters ? "ABC" : (page == .symbols ? "#+=" : "123"), size: small ? 16 : 18)
            cap.accessibilityLabel = page == .letters ? "Letters" : (page == .symbols ? "More symbols" : "Numbers")
            cap.activate = { [weak typing] in typing?.show(page) }
        case .globe:
            cap.show(symbol: "globe", size: 20)
            cap.accessibilityLabel = "Next keyboard"
            cap.activate = { [weak model] in model?.nextKeyboard() }
        case .emoji:
            cap.show(symbol: "face.smiling", size: 21)
            cap.accessibilityLabel = "Emoji"
            cap.activate = { [weak typing] in typing?.toggleEmoji() }
        case .mic:
            cap.show(symbol: "mic.fill", size: 20)
            cap.alpha = look.searching ? 0.4 : 1
            cap.accessibilityLabel = "Dictate with Hum"
            cap.activate = { [weak self] in self?.tap(.mic) }
        case .space:
            cap.show(text: "", size: 16)
            cap.accessibilityLabel = "Space"
            cap.activate = { [weak typing] in typing?.space() }
        case .enter:
            cap.show(symbol: look.enter.symbol, size: 19)
            cap.blue = look.enter.isBlue && look.enter.isEnabled
            cap.isDimmed = !look.enter.isEnabled
            cap.accessibilityLabel = look.enter.label
            cap.activate = { [weak typing] in typing?.newline() }
        case .delete:
            cap.show(symbol: "delete.left", size: 18.5, y: 1)
            cap.accessibilityLabel = "Delete"
            cap.activate = { [weak typing] in typing?.delete() }
        }
        cap.tintColor = cap.blue ? .white : cap.isDimmed ? .tertiaryLabel : UIColor(key.kind == .mic && look.micIsLive ? Theme.blue : Theme.ink)
    }

    /// Darkens held keys. Characters show their popup instead.
    private func highlight() {
        guard let layout = look?.layout else { return }
        var held = Set<Int>()
        var movingCursor = false
        for press in presses.active where !press.isSpent {
            if case .character = press.kind { continue }
            // After a page change another key sits under the finger; it is still the one held.
            held.insert(layout.index(at: press.start))
            if press.isMovingCursor { movingCursor = true }
        }
        for (index, key) in layout.keys.enumerated() {
            let cap = caps[index]
            cap.isPressed = held.contains(index)
            if key.kind == .delete { cap.show(symbol: cap.isPressed ? "delete.left.fill" : "delete.left", size: 18.5, y: 1) }
            cap.isBlank = movingCursor
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sync()
    }

    // MARK: - Fingers

    /// The few points above the keys belong to the top row.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: -4).contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        sync()
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            nextID += 1
            ids[ObjectIdentifier(touch)] = nextID
            schedule(nextID, after: presses.began(nextID, at: touch.location(in: self), time: touch.timestamp))
        }
        forwardGlobe(event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = ids[ObjectIdentifier(touch)] else { continue }
            for step in event?.coalescedTouches(for: touch) ?? [touch] { presses.moved(id, to: step.location(in: self)) }
        }
        forwardGlobe(event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        forwardGlobe(event)
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let id = ids.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            schedule(id, after: nil)
            presses.ended(id, at: touch.location(in: self), time: touch.timestamp)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forwardGlobe(event)
        for touch in touches {
            guard let id = ids.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            schedule(id, after: nil)
            presses.cancelled(id)
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stop() }
    }

    /// Lets go of every key, for example when the keyboard closes.
    func stop() {
        for hold in holds.values { hold.cancel() }
        holds = [:]
        ids = [:]
        presses.cancelAll()
        typing.keyPreview.dismiss(after: 0)
        popupPress = nil
        clearTrail()
    }

    func flush() { presses.commitPending(time: ProcessInfo.processInfo.systemUptime) }

    private func schedule(_ id: Int, after delay: TimeInterval?) {
        holds.removeValue(forKey: id)?.cancel()
        guard let delay else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            holds[id] = nil
            schedule(id, after: presses.hold(id))
        }
        holds[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// iOS handles its own globe key: a tap switches, a hold lists the keyboards.
    private func forwardGlobe(_ event: UIEvent?) {
        guard let event, presses.active.contains(where: { $0.kind == .globe }) else { return }
        model.keyboardList(from: self, with: event)
    }

    // MARK: - What the keys do

    var field: UUID? { typing.field }
    var isUpper: Bool { typing.isUpper }
    var canSwipe: Bool { typing.canSwipe }
    var canMoveCursor: Bool { typing.search == nil }

    func click() { typing.click() }
    func type(_ key: String, literal: Bool) { typing.type(key, playSound: false, literal: literal); sync() }
    func space() { typing.space(playSound: false); sync() }
    func enter() { typing.newline(playSound: false); sync() }
    func delete(word: Bool) { typing.delete(word: word, playSound: word); sync() }
    func shiftDown() { typing.shiftDown(); sync() }
    func shiftUp(used: Bool) { typing.shiftUp(used: used); sync() }
    func show(_ page: KeyLayout.Page) { typing.show(page, playSound: false); sync() }
    func swipe(_ points: [CGPoint], first: String, upper: Bool) { typing.finishSwipe(points, first: first, upper: upper); sync() }
    func moveCursor(by offset: Int) { typing.moveCursor(by: offset) }

    func tap(_ kind: KeyLayout.Kind) {
        switch kind {
        case .emoji: typing.toggleEmoji()
        case .mic: if typing.search == nil { model.micTapped() }
        default: break
        }
    }

    // MARK: - What the keys show

    func update(_ press: KeyPresses.Press) {
        highlight()
        if press.isMovingCursor { selection.selectionChanged() }
        guard let surface = typing.surface else { return }
        let preview = typing.keyPreview
        if press.isSwiping {
            if popupPress == press.id { hidePopup(after: 0) }
            drawTrail(press, on: surface)
        } else if let key = press.key, let text = press.character {
            let frame = convert(key.frame, to: surface)
            if let options = press.options {
                if popupPress != press.id || !popupOptions {
                    surface.addSubview(preview)
                    preview.show(options: options, key: frame)
                }
                preview.select(press.selected)
                popupOptions = true
                selection.selectionChanged()
            } else {
                surface.addSubview(preview)
                preview.show(label: key.isLetter && press.upper ? text.uppercased() : text, key: frame)
                popupOptions = false
            }
            popupPress = press.id
        } else if popupPress == press.id {
            hidePopup(after: 0)
        }
    }

    func finish(_ press: KeyPresses.Press, linger: TimeInterval) {
        highlight()
        if popupPress == press.id { hidePopup(after: linger) }
        if press.isSwiping { clearTrail() }
    }

    private func hidePopup(after delay: TimeInterval) {
        typing.keyPreview.dismiss(after: delay)
        popupPress = nil
        popupOptions = false
    }

    private func drawTrail(_ press: KeyPresses.Press, on surface: UIView) {
        let line = trail ?? {
            let line = CAShapeLayer()
            line.fillColor = nil
            line.lineWidth = 7
            line.lineCap = .round
            line.lineJoin = .round
            surface.layer.addSublayer(line)
            trail = line
            return line
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.strokeColor = UIColor.systemBlue.withAlphaComponent(0.52).cgColor
        let path = CGMutablePath()
        path.addLines(between: press.trace.suffix(90).map { convert(presses.layout.point(ofLetter: $0), to: surface) })
        line.path = path
        CATransaction.commit()
    }

    private func clearTrail() {
        trail?.removeFromSuperlayer()
        trail = nil
    }
}

/// One key, as on Apple's iOS 26 keyboard: one solid colour, no shadow.
private final class KeyCap: UIView {
    private let face = UIView()
    private let label = UILabel()
    private let icon = UIImageView()
    private var shown = ""
    private var offset: CGFloat = 0
    var activate: () -> Void = {}

    var isPressed = false { didSet { if isPressed != oldValue { paint() } } }
    var blue = false { didSet { if blue != oldValue { paint() } } }
    /// Return in an empty field that has nothing to send.
    var isDimmed = false { didSet { if isDimmed != oldValue { paint() } } }
    /// Apple's keys go blank while the space bar moves the cursor.
    var isBlank = false {
        didSet {
            guard isBlank != oldValue else { return }
            let alpha: CGFloat = isBlank ? 0 : 1
            UIView.animate(withDuration: 0.15) {
                self.label.alpha = alpha
                self.icon.alpha = alpha
            }
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        face.layer.cornerRadius = 9
        face.layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.textColor = UIColor(Theme.ink)
        icon.contentMode = .center
        for view in [face, label, icon] { addSubview(view) }
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityActivate() -> Bool { activate(); return true }

    func show(text: String, size: CGFloat, y: CGFloat = 0) {
        let key = "t\(size)\(text)"
        guard key != shown else { return }
        shown = key
        icon.isHidden = true
        label.isHidden = false
        label.font = .systemFont(ofSize: size)
        label.text = text
        offset = y
        setNeedsLayout()
    }

    func show(symbol: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular, y: CGFloat = 0) {
        let key = "s\(size)\(symbol)\(weight.rawValue)"
        guard key != shown else { return }
        shown = key
        label.isHidden = true
        icon.isHidden = false
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        offset = y
        setNeedsLayout()
    }

    private func paint() {
        face.backgroundColor = blue ? UIColor.systemBlue.withAlphaComponent(isPressed ? 0.7 : 1)
            : UIColor(isPressed || isDimmed ? Theme.keyPressed : Theme.key)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Lower rows (a phone on its side) get a smaller gap.
        face.frame = bounds.insetBy(dx: 3, dy: bounds.height < 45 ? 3 : 5.5)
        label.frame = bounds.offsetBy(dx: 0, dy: offset)
        icon.frame = bounds.offsetBy(dx: 0, dy: offset)
    }
}
