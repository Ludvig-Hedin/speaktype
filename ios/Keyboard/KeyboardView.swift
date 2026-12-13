import SwiftUI

/// The keyboard keeps the same footprint when switching between letters and emoji.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typing: Typing

    /// Apple's row pitch and key size (measured from iOS 26 screenshots).
    static let rowHeight: CGFloat = 54
    static let stripHeight: CGFloat = 36
    private static let top: CGFloat = 3
    private var rowHeight: CGFloat { Self.rowHeight }
    private let side: CGFloat = 3

    /// Five rows like Apple's four plus the number row. The strip above the keys only takes
    /// room while it has something to show, so the keys sit where Apple's do.
    static func height(strip: Bool) -> CGFloat {
        top + rowHeight * 5 + (strip ? stripHeight : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.hasStrip && typing.search == nil {
                strip.frame(height: Self.stripHeight)
            } else if !showsPanel && typing.panel == nil && typing.showPredictions {
                PredictionStrip(typing: typing, suggestions: typing.suggestions).frame(height: Self.stripHeight)
            } else if typing.search != nil && !showsPanel {
                EmojiMatches(typing: typing).frame(height: Self.stripHeight)
            }
            if showsPanel {
                DictationPanel(model: model)
                    .frame(height: rowHeight * 5)
                    .transition(.opacity)
            } else if typing.panel != nil && typing.search == nil {
                EmojiPanel(model: model, typing: typing)
                    .frame(height: rowHeight * 5 + (model.hasStrip ? 0 : Self.stripHeight))
            } else {
                keys
                    .frame(height: rowHeight * 5)
                    .transition(.opacity)
            }
        }
        .padding(.top, Self.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeOut(duration: 0.15), value: showsPanel)
    }

    private var showsPanel: Bool { model.showsPanel }

    // MARK: - Top strip: the dictation waiting to be typed, or a message

    @ViewBuilder
    private var strip: some View {
        if let text = model.waitingText, !showsPanel {
            HStack(spacing: 6) {
                Button(action: model.insertWaiting) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.insert").font(.system(size: 13, weight: .medium))
                        Text(text).lineLimit(1).truncationMode(.tail)
                    }
                    .font(.system(size: 14))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Theme.key, in: Capsule())
                }
                Button(action: model.dismissWaiting) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Dismiss")
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 8)
        } else if let message = model.stripMessage {
            Button(action: stripAction) {
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(stripIsError ? Theme.red : Theme.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
        } else {
            Color.clear
        }
    }

    private var stripIsError: Bool {
        if case .failed = model.mode { return true }
        return false
    }

    private func stripAction() {
        if case .needsAccess = model.mode { model.micTapped() }
    }

    // MARK: - Keys

    private var keys: some View {
        GeometryReader { geometry in
            let unit = (geometry.size.width - side * 2) / 11
            VStack(spacing: 0) {
                if let search = typing.search {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass")
                        Text(search.isEmpty ? "Search emoji" : search)
                            .foregroundStyle(search.isEmpty ? Theme.secondary : Theme.ink)
                            .lineLimit(1).truncationMode(.head)
                        Spacer()
                        Button { typing.stopSearch() } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 40, height: 42)
                        }.accessibilityLabel("Close search")
                    }
                    .foregroundStyle(Theme.ink).padding(.leading, 14)
                    .background(Theme.key, in: RoundedRectangle(cornerRadius: 9))
                    .padding(.horizontal, 3).frame(height: rowHeight)
                } else {
                    row(Self.numberRow, unit: unit * 1.1)
                }
                switch typing.page {
                case .letters:
                    VStack(spacing: 0) {
                        row(Self.letters[0], unit: unit, letters: true)
                        row(Self.letters[1], unit: unit, letters: true)
                        thirdRow(Self.letters[2], unit: unit)
                    }
                case .numbers:
                    row(Self.numbers[0], unit: unit)
                    row(Self.numbers[1], unit: unit)
                    thirdRow(Self.numbers[2], unit: unit)
                case .symbols:
                    row(Self.symbols[0], unit: unit)
                    row(Self.symbols[1], unit: unit)
                    thirdRow(Self.symbols[2], unit: unit)
                }
                bottomRow(unit: unit)
            }
            .padding(.horizontal, side)
        }
    }

    /// A row of plain keys, each `unit` wide, centred.
    private func row(_ keys: [String], unit: CGFloat, letters: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                keyView(key, letter: letters).frame(width: unit)
            }
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
    }

    @ViewBuilder
    private func keyView(_ key: String, letter: Bool) -> some View {
        CharacterTouchKey(key: key, label: label(key), typing: typing,
                          isLetter: letter && typing.search == nil)
    }

    private func label(_ key: String) -> String {
        typing.page == .letters && typing.isUpper ? key.uppercased() : key
    }

    /// Shift (or the page switch) on the left, delete on the right, like Apple's.
    private func thirdRow(_ keys: [String], unit: CGFloat) -> some View {
        let wide = unit * 1.29
        let letterWidth = typing.page == .letters ? unit : (unit * 11 - wide * 2 - unit * 0.6) / CGFloat(keys.count)
        return HStack(spacing: 0) {
            Group {
                switch typing.page {
                case .letters:
                    SpecialKey(action: typing.shiftTapped) {
                        Image(systemName: shiftIcon).font(.system(size: 19, weight: .medium))
                    }
                    .accessibilityLabel(typing.shift == .locked ? "Caps Lock" : "Shift")
                case .numbers:
                    SpecialKey(action: { typing.show(.symbols) }) { Text("#+=").font(.system(size: 16)) }
                        .accessibilityLabel("More symbols")
                case .symbols:
                    SpecialKey(action: { typing.show(.numbers) }) { Text("123").font(.system(size: 16)) }
                        .accessibilityLabel("Numbers")
                }
            }
            .frame(width: wide)
            Spacer(minLength: 0)
            ForEach(keys, id: \.self) { key in
                keyView(key, letter: typing.page == .letters).frame(width: letterWidth)
            }
            Spacer(minLength: 0)
            DeleteKey(action: typing.delete)
                .frame(width: wide)
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
    }

    private var shiftIcon: String {
        switch typing.shift {
        case .off: return "shift"
        case .once: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }

    /// Keep the microphone beside the smiley on every page, even when iOS requires a globe.
    private func bottomRow(unit: CGFloat) -> some View {
        HStack(spacing: 0) {
            SpecialKey(action: { typing.show(typing.page == .letters ? .numbers : .letters) }) {
                Text(typing.page == .letters ? "123" : "ABC").font(.system(size: 18))
            }
            .frame(width: unit * (model.showsGlobe ? 1.12 : 1.28))
            .accessibilityLabel(typing.page == .letters ? "Numbers" : "Letters")
            if model.showsGlobe {
                SpecialKey(action: model.nextKeyboard) {
                    Image(systemName: "globe").font(.system(size: 20))
                }
                .frame(width: unit * 1.08)
                .accessibilityLabel("Next keyboard")
            }
            SpecialKey(action: typing.toggleEmoji) {
                Image(systemName: "face.smiling").font(.system(size: 21))
            }
            .accessibilityLabel("Emoji")
            .frame(width: unit * (model.showsGlobe ? 1.08 : 1.22))
            MicKey(model: model)
                .disabled(typing.search != nil)
                .opacity(typing.search == nil ? 1 : 0.4)
                .frame(width: unit * (model.showsGlobe ? 1.08 : 1.22))
            CharacterKey(label: "", accessibility: "Space") { typing.space() }
            CharacterTouchKey(key: ".", label: ".", typing: typing, isLetter: false)
                .accessibilityLabel("Full stop")
                .frame(width: unit)
            CharacterTouchKey(key: "@", label: "@", typing: typing, isLetter: false)
                .accessibilityLabel("At")
                .frame(width: unit)
            SpecialKey(action: typing.newline) {
                Image(systemName: "return").font(.system(size: 19))
            }
            .frame(width: unit * (model.showsGlobe ? 1.54 : 1.94))
            .accessibilityLabel("Return")
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
    }

    // MARK: - Layouts

    /// The number row stays on every page.
    static let numberRow = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

    /// Apple's Swedish layout.
    static let letters = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p", "å"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l", "ö", "ä"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    static let numbers = [
        ["-", "/", ":", ";", "(", ")", "kr", "&", "@", "\"", "+"],
        ["€", "$", "£", "%", "*", "=", "#", "_", "<", ">", "~"],
        [".", ",", "?", "!", "'"],
    ]

    static let symbols = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "§"],
        ["_", "\\", "|", "~", "<", ">", "€", "$", "£", "¥", "·"],
        [".", ",", "?", "!", "'"],
    ]
}

private struct PredictionStrip: View {
    @ObservedObject var typing: Typing
    @ObservedObject var suggestions: Typing.Suggestions

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(suggestions.words.enumerated()), id: \.offset) { index, word in
                if index > 0 { Rectangle().fill(Theme.ink.opacity(0.16)).frame(width: 0.5, height: 18) }
                Button { typing.accept(word) } label: {
                    Text(typing.display(word)).font(.system(size: 16)).foregroundStyle(Theme.ink)
                        .lineLimit(1).minimumScaleFactor(0.78)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - Dictation panel (while Hum listens)

private struct DictationPanel: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 14) {
            Text(statusText)
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.15), value: statusText)
            HStack(spacing: 0) {
                Group {
                    if case .recording(let since) = model.mode {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            Text(Duration.seconds(max(0, context.date.timeIntervalSince(since))).clock)
                                .font(.system(size: 15, weight: .medium).monospacedDigit())
                                .foregroundStyle(Theme.ink)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 80)
                Spacer()
                button
                Spacer()
                Group {
                    if case .recording = model.mode {
                        Button(action: model.cancelTapped) {
                            Text("Cancel")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 80, height: 44)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 80)
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusText: String {
        switch model.mode {
        case .opening: return "Opening Hum…"
        case .starting: return "Starting…"
        case .recording: return "Listening. Tap to finish."
        case .transcribing: return "Transcribing…"
        case .inserted: return "Done"
        default: return ""
        }
    }

    private var button: some View {
        Button(action: model.micTapped) {
            ZStack {
                Circle().fill(fill)
                content
            }
            .frame(width: 84, height: 84)
        }
        .buttonStyle(KeyPressScale())
        .accessibilityLabel(model.mode == .transcribing ? "Transcribing" : "Finish dictation")
        .animation(.easeOut(duration: 0.18), value: model.mode)
    }

    @ViewBuilder
    private var content: some View {
        switch model.mode {
        case .recording:
            VStack(spacing: 6) {
                LevelBars(level: model.level, color: Theme.onInk)
                RoundedRectangle(cornerRadius: 3).fill(Theme.onInk).frame(width: 14, height: 14)
            }
        case .inserted:
            Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.ink)
        default:
            ProgressView().tint(Theme.ink)
        }
    }

    private var fill: Color {
        if case .recording = model.mode { return Theme.ink }
        return Theme.key
    }
}

// MARK: - Keys

/// The look of one key, as on Apple's iOS 26 keyboard: one solid colour for every key, no
/// shadow. The touch area also covers the gap around it, like Apple's.
struct KeyFace<Label: View>: View {
    let pressed: Bool
    @ViewBuilder var label: Label

    var body: some View {
        label
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pressed ? Theme.keyPressed : Theme.key,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.horizontal, 3)
            .padding(.vertical, 5.5)
            .contentShape(Rectangle())
    }
}

private struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyFace(pressed: configuration.isPressed) { configuration.label }
    }
}

private struct CharacterKey: View {
    let label: String
    let accessibility: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Apple's key letters: a touch smaller than 23 pt, sitting a point above centre.
            Text(label).font(.system(size: 22.5)).offset(y: -1)
        }
        .buttonStyle(KeyPress())
        .accessibilityLabel(accessibility)
    }
}

struct SpecialKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(KeyPress())
    }
}

/// Hum's microphone: speech to text with the model chosen in the Hum app. Blue while the
/// microphone is on, so the next dictation starts right away.
private struct MicKey: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        Button(action: model.micTapped) {
            Image(systemName: "mic.fill")
                .font(.system(size: 20))
                .foregroundStyle(model.micIsLive ? Theme.blue : Theme.ink)
        }
        .buttonStyle(KeyPress())
        .accessibilityLabel("Dictate with Hum")
    }
}

/// Deletes once on touch, then repeats while held, like Apple's key. The repeat stops when the
/// finger lifts, when iOS cancels the touch, and when the key goes away.
struct DeleteKey: View {
    let action: () -> Void
    var plain = false
    @State private var held = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        Group {
            if plain {
                Image(systemName: held ? "delete.left.fill" : "delete.left")
                    .font(.system(size: 19))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            } else {
                KeyFace(pressed: held) {
                    Image(systemName: held ? "delete.left.fill" : "delete.left")
                        .font(.system(size: 18.5))
                        .offset(y: 1)
                }
            }
        }
        // UIKit touches always end or cancel, so the repeat can never be left running.
        .overlay(TouchTracker { down in down ? start() : stop() })
        .onDisappear { stop() }
        .accessibilityLabel("Delete")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private func start() {
        guard !held else { return }
        held = true
        action()
        repeater = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    private func stop() {
        held = false
        repeater?.cancel()
        repeater = nil
    }
}

/// Reports finger down and up from UIKit, which always ends or cancels a touch it began.
private struct TouchTracker: UIViewRepresentable {
    let changed: (Bool) -> Void

    func makeUIView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false
        view.changed = changed
        return view
    }

    func updateUIView(_ view: TrackerView, context: Context) {
        view.changed = changed
    }

    final class TrackerView: UIView {
        var changed: ((Bool) -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { changed?(true) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { changed?(false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { changed?(false) }
        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil { changed?(false) }
        }
    }
}

struct KeyPressScale: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - What the keyboard shows

extension KeyboardModel {
    /// While Hum listens or works, the dictation panel takes the keys' place.
    var showsPanel: Bool {
        switch mode {
        case .recording, .transcribing, .opening, .starting, .inserted: return true
        default: return false
        }
    }

    var stripMessage: String? {
        switch mode {
        case .needsAccess: return "Allow Full Access to dictate with Hum. Tap to set up."
        case .failed(let message): return message
        default: return nil
        }
    }

    /// The strip above the keys: a dictation waiting to be typed, or a message.
    var hasStrip: Bool {
        (waitingText != nil && !showsPanel) || stripMessage != nil
    }
}
