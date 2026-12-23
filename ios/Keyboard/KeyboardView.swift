import SwiftUI

/// The keyboard keeps the same footprint when switching between letters and emoji.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typing: Typing

    @ObservedObject var metrics: KeyboardMetrics

    static let top: CGFloat = 3
    /// Apple's row pitch (measured from iOS 26 screenshots).
    private var rowHeight: CGFloat { metrics.rowHeight }

    var body: some View {
        VStack(spacing: 0) {
            if model.hasStrip && typing.search == nil {
                strip.frame(height: metrics.stripHeight)
            } else if !showsPanel && typing.panel == nil && typing.showPredictions {
                PredictionStrip(typing: typing, suggestions: typing.suggestions).frame(height: metrics.stripHeight)
            } else if typing.search != nil && !showsPanel {
                EmojiMatches(typing: typing).frame(height: metrics.stripHeight)
            }
            if showsPanel {
                DictationPanel(model: model)
                    .frame(height: rowHeight * 5)
                    .transition(.opacity)
            } else if typing.panel != nil && typing.search == nil {
                EmojiPanel(model: model, typing: typing)
                    .frame(height: rowHeight * 5 + (model.hasStrip ? 0 : metrics.stripHeight))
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
                .padding(.horizontal, 6).frame(height: rowHeight)
            }
            KeyPlane(model: model, typing: typing, rowHeight: rowHeight, micIsLive: model.micIsLive,
                     searching: typing.search != nil, page: typing.page, shift: typing.shift)
        }
    }
}

/// The size of the rows. A phone on its side gets lower ones, like Apple's keyboard.
@MainActor
final class KeyboardMetrics: ObservableObject {
    @Published private(set) var rowHeight: CGFloat = 54
    @Published private(set) var stripHeight: CGFloat = 36

    func fit(width: CGFloat) {
        let sideways = width > 500
        let row: CGFloat = sideways ? 38 : 54
        guard row != rowHeight else { return }
        rowHeight = row
        stripHeight = sideways ? 32 : 36
    }

    /// Five rows (Apple's four and the number row) and the strip above them.
    func height(strip: Bool) -> CGFloat { KeyboardView.top + rowHeight * 5 + (strip ? stripHeight : 0) }
}

private struct PredictionStrip: View {
    @ObservedObject var typing: Typing
    @ObservedObject var suggestions: Typing.Suggestions

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(suggestions.items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    // No line beside the highlighted word, like Apple's.
                    let line = item.role != .fix && suggestions.items[index - 1].role != .fix
                    Rectangle().fill(Theme.ink.opacity(line ? 0.16 : 0)).frame(width: 0.5, height: 18)
                }
                Button { typing.accept(item) } label: {
                    Text(typing.display(item)).font(.system(size: 16)).foregroundStyle(Theme.ink)
                        .lineLimit(1).minimumScaleFactor(0.78)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            // The word the space bar will type.
                            if item.role == .fix {
                                Capsule().fill(Theme.key.opacity(0.42))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // Always thirds, like Apple's.
            if !suggestions.items.isEmpty {
                ForEach(suggestions.items.count..<max(3, suggestions.items.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                }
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

/// The emoji page's delete key: deletes once on touch, then repeats while held. The repeat stops
/// when the finger lifts, when iOS cancels the touch, and when the key goes away.
struct DeleteKey: View {
    let action: () -> Void
    @State private var held = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        Image(systemName: held ? "delete.left.fill" : "delete.left")
            .font(.system(size: 19))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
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
