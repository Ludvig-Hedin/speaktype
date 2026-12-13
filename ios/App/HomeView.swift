import AVFoundation
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var engine: DictationEngine
    @EnvironmentObject private var setup: SetupState
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var router: AppRouter
    @State private var startedHere = false
    @State private var copied = false

    var body: some View {
        Page(title: "Hum") {
            recorder
            if !setup.isComplete { SetupBox() }
            recent
        }
        .onChange(of: engine.lastTranscript) { _, text in
            copied = false
            // Dictated with the button here: the text is ready to paste anywhere.
            guard startedHere, let text, engine.status.phase == .finished else { return }
            UIPasteboard.general.string = text
            copied = true
            startedHere = false
        }
    }

    // MARK: - Record

    private var recorder: some View {
        Box {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 16) {
                    RecordButton(phase: engine.status.phase, level: engine.level) {
                        if engine.status.phase != .recording { startedHere = true }
                        engine.toggleFromApp()
                    }
                    .padding(.top, 8)
                    status(now: context.date)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private func status(now: Date) -> some View {
        switch engine.status.phase {
        case .recording:
            VStack(spacing: 4) {
                Text(Duration.seconds(max(0, now.timeIntervalSince(engine.status.startedAt ?? now))).clock)
                    .font(.inter(20, 500).monospacedDigit())
                    .foregroundStyle(Hum.ink)
                Text("Tap to stop. To dictate into another app, switch back to it and keep talking.")
                    .font(.humSmall).foregroundStyle(Hum.ink2).multilineTextAlignment(.center)
                Button("Cancel") { engine.cancelFromApp() }
                    .buttonStyle(.humSecondary)
                    .padding(.top, 8)
            }
        case .transcribing:
            HStack(spacing: 8) {
                ProgressView()
                Text("Writing…").font(.humLabel).foregroundStyle(Hum.ink)
            }
        default:
            VStack(spacing: 12) {
                if engine.status.phase == .finished, let text = engine.lastTranscript {
                    Text(text)
                        .font(.humBody)
                        .foregroundStyle(Hum.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Hum.box, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = text
                        copied = true
                    }
                    .buttonStyle(.humSecondary)
                } else {
                    Text("Tap to dictate. The text is copied, ready to paste.")
                        .font(.humSmall).foregroundStyle(Hum.ink2).multilineTextAlignment(.center)
                }
                if let error = engine.status.error {
                    Text(error).font(.humSmall).foregroundStyle(Hum.red).multilineTextAlignment(.center)
                }
                if engine.isOn {
                    HStack(spacing: 8) {
                        Circle().fill(Hum.blue).frame(width: 7, height: 7)
                        Text("Keyboard microphone on · turns off in \(Duration.seconds(max(0, engine.status.expires.timeIntervalSince(now))).clock)")
                            .font(.humMeta).foregroundStyle(Hum.ink2).monospacedDigit()
                        Button("Turn off") { engine.turnOff() }
                            .font(.inter(13, 500)).foregroundStyle(Hum.ink)
                    }
                }
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var recent: some View {
        let dictations = library.dictations
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("History").font(.humHeading).foregroundStyle(Hum.ink)
                Spacer()
                if dictations.count > 8 {
                    Button { router.homePath.append(.history) } label: {
                        HStack(spacing: 2) {
                            Text("View all")
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        }
                        .font(.inter(15, 500)).foregroundStyle(Hum.ink2)
                    }
                }
            }
            if dictations.isEmpty {
                Box {
                    EmptyState(icon: "waveform", title: "No transcriptions yet",
                               message: "What you dictate here or with the Hum keyboard shows up here.")
                }
            } else {
                DictationList(items: Array(dictations.prefix(8)))
            }
        }
    }
}

// MARK: - Record button

/// The big round button: ink with a microphone, red with a stop square while recording.
struct RecordButton: View {
    let phase: DictationStatus.Phase
    let level: Float
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(phase == .recording ? Hum.red : Hum.ink)
                    .frame(width: 84, height: 84)
                if phase == .recording {
                    Circle()
                        .stroke(Hum.red.opacity(0.25), lineWidth: 8)
                        .frame(width: 84 + CGFloat(level) * 28, height: 84 + CGFloat(level) * 28)
                        .animation(.easeOut(duration: 0.12), value: level)
                    RoundedRectangle(cornerRadius: 5).fill(.white).frame(width: 26, height: 26)
                } else if phase == .transcribing {
                    ProgressView().tint(Hum.onInk)
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 30, weight: .medium)).foregroundStyle(Hum.onInk)
                }
            }
            .frame(width: 112, height: 112)
            .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .disabled(phase == .transcribing)
        .accessibilityLabel(phase == .recording ? "Stop dictating" : "Dictate")
        .sensoryFeedback(.impact(weight: .medium), trigger: phase == .recording)
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Hum.animation, value: configuration.isPressed)
    }
}

// MARK: - Dictation list

/// Dictations grouped by day, one box per day.
struct DictationList: View {
    let items: [HistoryItem]
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Labels.groupedByDay(items), id: \.day) { group in
                Box(title: group.day) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider() }
                        Button { router.homePath.append(.dictation(item.id)) } label: {
                            DictationRow(item: item)
                        }
                        .buttonStyle(RowPress())
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.transcript }
                            Button("Delete", systemImage: "trash", role: .destructive) { library.delete(item.id) }
                        }
                    }
                }
            }
        }
    }
}

struct DictationRow: View {
    let item: HistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.transcript)
                .font(.humBody)
                .foregroundStyle(Hum.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(meta).font(.humMeta).foregroundStyle(Hum.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var meta: String {
        var parts = [Labels.time(item.date), "\(item.wordCount) \(item.wordCount == 1 ? "word" : "words")"]
        if item.fromSync == true { parts.append("From your Mac") }
        return parts.joined(separator: " · ")
    }
}

/// Rows highlight softly while pressed.
struct RowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? Hum.plate : .clear)
    }
}

// MARK: - All history

struct HistoryView: View {
    @EnvironmentObject private var library: Library
    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        Page(title: "History") {
            let items = filtered
            if items.isEmpty {
                Box {
                    if query.isEmpty {
                        EmptyState(icon: "waveform", title: "No transcriptions yet",
                                   message: "What you dictate here or with the Hum keyboard shows up here.")
                    } else {
                        EmptyState(icon: "magnifyingglass", title: "No matches", message: "Nothing you dictated contains “\(query)”.")
                    }
                }
            } else {
                DictationList(items: items)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic))
        .toolbar {
            if !library.dictations.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear All") { confirmClear = true }
                }
            }
        }
        .alert("Clear All", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) { library.deleteAllDictations() }
        } message: {
            Text("This removes your saved transcripts from this iPhone.")
        }
    }

    private var filtered: [HistoryItem] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return library.dictations }
        return library.dictations.filter { item in
            words.allSatisfy { item.transcript.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

struct DictationDetailView: View {
    let id: UUID
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        Page(title: "Dictation") {
            if let item = library.item(id) {
                Text(Labels.meta(item)).font(.humSmall).foregroundStyle(Hum.ink2)
                Text(item.transcript)
                    .font(.humBody)
                    .foregroundStyle(Hum.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = item.transcript
                        copied = true
                    }
                    .buttonStyle(.humPrimary)
                    ShareLink(item: item.transcript) { Text("Share") }
                        .buttonStyle(.humSecondary)
                    Spacer()
                    Button("Delete") {
                        library.delete(id)
                        dismiss()
                    }
                    .buttonStyle(.humDanger)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Setup

/// Shown on Home until Hum is ready: microphone, keyboard, Full Access, speech.
struct SetupBox: View {
    @EnvironmentObject private var engine: DictationEngine
    @EnvironmentObject private var setup: SetupState
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        Box(title: "Setup", footer: setup.keyboardReady ? nil
            : "Settings opens on Hum. Tap Keyboards, turn on Hum and Allow Full Access. Full Access only lets the keyboard talk to this app; Hum never sees what you type.") {
            SetupRows()
            RowDivider()
            SetupRow(title: "Speech to text", done: setup.hasSpeech, doneLabel: "Ready", action: "Set up") {
                router.tab = .settings
            }
        }
    }
}

/// Microphone, keyboard and Full Access rows, used on Home and in Settings.
struct SetupRows: View {
    @EnvironmentObject private var engine: DictationEngine
    @EnvironmentObject private var setup: SetupState

    var body: some View {
        SetupRow(title: "Microphone", done: !engine.micDenied && micAllowed,
                 doneLabel: "Allowed", action: engine.micDenied ? "Open Settings" : "Allow") {
            if engine.micDenied { openSystemSettings() } else { engine.turnOnWithoutRecording() }
        }
        RowDivider()
        SetupRow(title: "Hum keyboard", done: setup.keyboardAdded, doneLabel: "Added", action: "Add") { openSystemSettings() }
        RowDivider()
        SetupRow(title: "Allow Full Access", done: setup.fullAccess, doneLabel: "On", action: "Turn on") { openSystemSettings() }
    }

    private var micAllowed: Bool {
        #if DEBUG
        if SnapshotDirector.isActive { return true }
        #endif
        return AVAudioApplication.shared.recordPermission == .granted
    }
}

func openSystemSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

struct SetupRow: View {
    let title: String
    let done: Bool
    let doneLabel: String
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.humBody).foregroundStyle(Hum.ink)
            Spacer()
            if done {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                    Text(doneLabel)
                }
                .font(.humBody)
                .foregroundStyle(Hum.green)
            } else {
                Button(action, action: perform)
                    .font(.inter(16, 500))
                    .foregroundStyle(Hum.blue)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }
}
