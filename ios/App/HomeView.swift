import AVFoundation
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var engine: DictationEngine
    @EnvironmentObject private var setup: SetupState
    @State private var pasteFailed = false
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Hum")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.4)
                    .padding(.top, 8)

                session
                setupSection
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .background(Theme.frame.ignoresSafeArea())
        .tint(Theme.blue)
    }

    // MARK: - Session

    private var session: some View {
        Panel {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 14) {
                    switch engine.status.phase {
                    case .recording:
                        HStack(spacing: 10) {
                            LevelBars(level: engine.level, color: Theme.red)
                            Text(elapsed(since: engine.status.startedAt, now: context.date))
                                .font(.system(size: 15, weight: .medium).monospacedDigit())
                        }
                        Text("Listening. Go back to your app to keep writing: tap ◀ at the top left.")
                            .foregroundStyle(Theme.secondary)
                        HStack(spacing: 8) {
                            PillButton("Done", style: .primary) { engine.toggleFromApp() }
                            PillButton("Cancel", style: .secondary) { engine.cancelFromApp() }
                        }
                    case .transcribing:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Writing…").font(.system(size: 15, weight: .medium))
                        }
                    default:
                        header(now: context.date)
                        if let text = engine.lastTranscript, engine.status.phase == .finished {
                            Text(text)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.frame, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if let error = engine.status.error {
                            Text(error).foregroundStyle(Theme.red)
                        }
                        HStack(spacing: 8) {
                            PillButton("Dictate", style: .primary) { engine.toggleFromApp() }
                            if engine.isOn {
                                PillButton("Turn off microphone", style: .secondary) { engine.turnOff() }
                            }
                            if engine.status.phase == .finished, let text = engine.lastTranscript {
                                PillButton(copied ? "Copied" : "Copy", style: .secondary) {
                                    UIPasteboard.general.string = text
                                    copied = true
                                }
                            }
                        }
                    }
                }
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: engine.lastTranscript) { _, _ in copied = false }
    }

    @ViewBuilder
    private func header(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(engine.isOn ? Theme.blue : Theme.secondary.opacity(0.5)).frame(width: 8, height: 8)
                Text(engine.isOn ? "Microphone on" : "Microphone off")
                    .font(.system(size: 17, weight: .semibold))
            }
            Text(engine.isOn
                 ? "Tap the microphone on the Hum keyboard to dictate. Turns off in \(remaining(until: engine.status.expires, now: now))."
                 : "Tap the microphone on the Hum keyboard in any app. Hum opens for a moment, then you go back and talk.")
                .foregroundStyle(Theme.secondary)
        }
    }

    // MARK: - Setup

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SETUP")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            Panel(padding: 0) {
                VStack(spacing: 0) {
                    SetupRow(title: "Microphone", done: !engine.micDenied && micAllowed,
                             doneLabel: "Allowed", action: engine.micDenied ? "Open Settings" : "Allow") {
                        if engine.micDenied { openSettings() } else { engine.turnOnWithoutRecording() }
                    }
                    Divider().overlay(Theme.hairline).padding(.leading, 16)
                    SetupRow(title: "Hum keyboard", done: setup.keyboardAdded, doneLabel: "Added", action: "Add") { openSettings() }
                    Divider().overlay(Theme.hairline).padding(.leading, 16)
                    SetupRow(title: "Allow Full Access", done: setup.fullAccess, doneLabel: "On", action: "Turn on") { openSettings() }
                    Divider().overlay(Theme.hairline).padding(.leading, 16)
                    SetupRow(title: "OpenRouter key", done: setup.hasKey, doneLabel: "Saved",
                             action: pasteFailed ? "Copy a key first" : "Paste") {
                        pasteFailed = !setup.savePastedKey(UIPasteboard.general.string)
                    }
                }
            }
            if !setup.keyboardAdded || !setup.fullAccess {
                Text("Settings opens on Hum. Tap Keyboards, turn on Hum and Allow Full Access. Full Access only lets the keyboard talk to this app; Hum never sees what you type.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var micAllowed: Bool { AVAudioApplication.shared.recordPermission == .granted }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func elapsed(since start: Date?, now: Date) -> String {
        Duration.seconds(max(0, now.timeIntervalSince(start ?? now))).clock
    }

    private func remaining(until end: Date, now: Date) -> String {
        Duration.seconds(max(0, end.timeIntervalSince(now))).clock
    }
}

// MARK: - Pieces

struct Panel<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
    }
}

struct PillButton: View {
    enum Style { case primary, secondary }
    let title: String
    let style: Style
    let action: () -> Void

    init(_ title: String, style: Style, action: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .padding(.horizontal, 16)
                .frame(height: 40)
                .foregroundStyle(style == .primary ? Theme.onInk : Theme.ink)
                .background(style == .primary ? Theme.ink : Theme.frame, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct SetupRow: View {
    let title: String
    let done: Bool
    let doneLabel: String
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.system(size: 15))
            Spacer()
            if done {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                    Text(doneLabel)
                }
                .font(.system(size: 15))
                .foregroundStyle(Theme.green)
            } else {
                Button(action, action: perform)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.blue)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
    }
}
