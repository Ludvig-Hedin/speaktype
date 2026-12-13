import SwiftUI

/// A dictation keyboard: one big microphone, plus space, delete and return so you can
/// finish a sentence without switching. The globe goes back to Apple's keyboard for typing.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            topLine
                .frame(height: 36)
            Spacer(minLength: 0)
            center
            Spacer(minLength: 0)
            bottomRow
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top line: status, or the dictation waiting to be typed

    @ViewBuilder
    private var topLine: some View {
        if let text = model.waitingText, !isBusy {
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
            .padding(.horizontal, 6)
        } else {
            Text(statusText)
                .font(.system(size: 14))
                .foregroundStyle(statusColor)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.15), value: statusText)
        }
    }

    private var isBusy: Bool {
        switch model.mode {
        case .recording, .transcribing, .opening, .starting: return true
        default: return false
        }
    }

    private var statusText: String {
        switch model.mode {
        case .needsAccess: return "Turn on Allow Full Access to dictate. Tap to set up."
        case .idle: return model.micIsLive ? "Tap to talk" : "Tap to talk. Hum opens for a moment."
        case .opening: return "Opening Hum…"
        case .starting: return "Starting…"
        case .recording: return "Listening. Tap to finish."
        case .transcribing: return "Writing…"
        case .inserted: return "Done"
        case .failed(let message): return message
        }
    }

    private var statusColor: Color {
        if case .failed = model.mode { return Theme.red }
        return Theme.secondary
    }

    // MARK: - Microphone

    private var center: some View {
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
            .frame(width: 72)

            Spacer()
            micButton
            Spacer()

            Group {
                if case .recording = model.mode {
                    Button(action: model.cancelTapped) {
                        Text("Cancel")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 72, height: 44)
                    }
                } else {
                    Color.clear
                }
            }
            .frame(width: 72)
        }
        .padding(.horizontal, 12)
    }

    private var micButton: some View {
        Button(action: model.micTapped) {
            ZStack {
                Circle()
                    .fill(micFill)
                    .shadow(color: Theme.keyShadow.opacity(0.5), radius: 0, y: 1)
                micContent
            }
            .frame(width: 84, height: 84)
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(micLabel)
        .animation(.easeOut(duration: 0.18), value: model.mode)
    }

    @ViewBuilder
    private var micContent: some View {
        switch model.mode {
        case .recording:
            VStack(spacing: 6) {
                LevelBars(level: model.level, color: Theme.onInk)
                RoundedRectangle(cornerRadius: 3).fill(Theme.onInk).frame(width: 14, height: 14)
            }
        case .transcribing, .opening, .starting:
            ProgressView().tint(Theme.ink)
        case .inserted:
            Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.ink)
        default:
            Image(systemName: "mic.fill").font(.system(size: 30, weight: .medium)).foregroundStyle(Theme.onInk)
        }
    }

    private var micFill: Color {
        switch model.mode {
        case .transcribing, .opening, .starting, .inserted: return Theme.key
        default: return Theme.ink
        }
    }

    private var micLabel: String {
        if case .recording = model.mode { return "Finish dictation" }
        return "Dictate"
    }

    // MARK: - Bottom row

    private var bottomRow: some View {
        HStack(spacing: 6) {
            if model.showsGlobe {
                KeyCap(special: true, action: model.nextKeyboard) {
                    Image(systemName: "globe").font(.system(size: 19))
                }
                .frame(width: 46)
                .accessibilityLabel("Next keyboard")
            }
            KeyCap(special: false, action: model.space) {
                Text("space").font(.system(size: 16))
            }
            DeleteKey(action: model.delete)
                .frame(width: 52)
            KeyCap(special: true, action: model.newline) {
                Image(systemName: "return").font(.system(size: 18))
            }
            .frame(width: 72)
            .accessibilityLabel("Return")
        }
        .frame(height: 46)
    }
}

// MARK: - Keys

struct KeyCap<Label: View>: View {
    let special: Bool
    let action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) {
            label
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(special ? Theme.keySpecial : Theme.key, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: Theme.keyShadow.opacity(0.6), radius: 0, y: 1)
        }
        .buttonStyle(PressScale(scale: 1, dim: true))
    }
}

/// Deletes once on touch, then repeats while held, like Apple's key.
struct DeleteKey: View {
    let action: () -> Void
    @State private var held = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 19))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(held ? Theme.key : Theme.keySpecial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: Theme.keyShadow.opacity(0.6), radius: 0, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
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
                    .onEnded { _ in
                        held = false
                        repeater?.cancel()
                    }
            )
            .accessibilityLabel("Delete")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.94
    var dim = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(dim && configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
