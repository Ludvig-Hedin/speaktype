import SwiftUI

/// The "Software Update" window: what is new, how updates are handled, and the choice.
struct UpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var updateService = UpdateService.shared
    @AppStorage("autoUpdate") private var autoUpdate = true
    @AppStorage(UpdateService.autoInstallKey) private var autoInstall = false

    let update: AppVersion
    let appName = "Hum"

    static let width: CGFloat = 500
    private static let iconSize: CGFloat = 64
    private static let notesMaxHeight: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if !update.releaseNotes.isEmpty { whatsNew }
            if let error = updateService.installError { errorMessage(error) }
            // Progress takes the place of the checkboxes, so nothing moves when it starts.
            ZStack(alignment: .topLeading) {
                preferences
                    .opacity(updateService.isInstalling ? 0 : 1)
                    .disabled(updateService.isInstalling)
                    .accessibilityHidden(updateService.isInstalling)
                if updateService.isInstalling { progress }
            }
            .frame(height: 50, alignment: .topLeading)
            actions
        }
        .padding(.horizontal, 24)
        // Clears the close button, which sits on the content.
        .padding(.top, 44)
        .padding(.bottom, 24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.bgContent)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: Self.iconSize, height: Self.iconSize)
                // The icon file has a clear margin; line its visible edge up with the content.
                .padding(.leading, -6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("A new version of \(appName) is available!")
                    .font(Typography.displaySmall)
                    .appleTitleTracking()
                    .foregroundStyle(Color.textPrimary)
                Text("\(appName) \(update.version) is now available. You currently have \(AppVersion.currentVersion).")
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - What's new

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What's New in Version \(update.version)")
                .font(Typography.headlineSmall)
                .foregroundStyle(Color.textPrimary)
                .padding(.horizontal, 16)
                .padding(.top, 14)

            // As tall as the notes, up to a limit; longer notes scroll.
            notes
                .hidden()
                .frame(maxHeight: Self.notesMaxHeight, alignment: .top)
                .overlay { ScrollView { notes }.scrollBounceBehavior(.basedOnSize) }
        }
        .themedCard(padding: 0)
    }

    private var notes: some View {
        let single = update.releaseNotes.count == 1
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(update.releaseNotes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if !single { Text("•").foregroundStyle(Color.textMuted).accessibilityHidden(true) }
                    Text(Self.formatted(note))
                        .foregroundStyle(Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(Typography.bodyMedium)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    /// Release notes are Markdown: show **bold** and links instead of the raw marks.
    private static func formatted(_ note: String) -> AttributedString {
        var text = (try? AttributedString(
            markdown: note, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(note)
        for run in text.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            text[run.range].inlinePresentationIntent = nil
            text[run.range].font = .inter(13.5, 550)
            text[run.range].foregroundColor = .textPrimary
        }
        return text
    }

    // MARK: - Error

    private func errorMessage(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.accentWarning)
            Text(error)
                .foregroundStyle(Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Typography.bodySmall)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            Color.accentWarning.opacity(0.1),
            in: RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous))
    }

    // MARK: - Update preferences

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $autoUpdate) { preferenceLabel("Check for updates automatically") }
            Toggle(isOn: $autoInstall) { preferenceLabel("Install updates automatically") }
                .disabled(!autoUpdate)
                .help("Hum restarts by itself when you're not using your Mac.")
        }
        .toggleStyle(.appCheckbox)
        .clickActionPointerCursor()
    }

    private func preferenceLabel(_ text: String) -> some View {
        Text(text)
            .font(Typography.bodySmall)
            .foregroundStyle(Color.textSecondary)
    }

    // MARK: - Progress

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(updateService.installPhase)
                    .foregroundStyle(Color.textPrimary)
                Spacer()
                Text("\(Int(updateService.installProgress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }
            .font(Typography.labelMedium)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.textPrimary.opacity(0.1))
                    Capsule().fill(Color.controlAccent)
                        .frame(width: max(proxy.size.width * updateService.installProgress, 4))
                        .animation(.linear(duration: 0.15), value: updateService.installProgress)
                }
            }
            .frame(height: 4)
            .accessibilityElement()
            .accessibilityLabel(updateService.installPhase)
            .accessibilityValue("\(Int(updateService.installProgress * 100))%")

            Text(updateService.installStatus)
                .font(Typography.caption)
                .monospacedDigit()
                .foregroundStyle(Color.textMuted)
                .lineLimit(1)
        }
    }

    // MARK: - Actions

    private var actions: some View {
        HStack(spacing: 8) {
            if updateService.isInstalling {
                Spacer()
                Button("Update in progress…") {}
                    .buttonStyle(.stPrimary)
                    .disabled(true)
                    .opacity(0.45)
            } else {
                Button("Skip This Version") {
                    updateService.skipVersion(update.version)
                    dismiss()
                }
                .buttonStyle(.stGhost)
                // Line the words up with the content above, not the invisible pill.
                .padding(.leading, -12)

                Spacer()

                Button {
                    updateService.markReminderShown()
                    dismiss()
                } label: {
                    Text("Remind Me Later").frame(height: 20)  // as tall as Install Update
                }
                .buttonStyle(.stSecondary)

                Button("Install Update") {
                    updateService.installUpdate(url: update.downloadURL)
                }
                .buttonStyle(.stPrimary)
            }
        }
        .frame(height: 32)
    }
}

extension UpdateSheet {
    /// Same frame as the main window: no title bar, the close button sits on the content.
    static func makeWindow<Content: View>(_ content: Content, title: String = "Software Update") -> NSWindow {
        let host = NSHostingController(rootView: content)
        // The content leaves room for the close button itself; no extra title bar space.
        host.safeAreaRegions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        // Hidden, but still read by VoiceOver and listed in the Window menu.
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        // SwiftUI sizes the window only once it shows; center() needs the size before that.
        window.setContentSize(host.view.fittingSize)
        window.isMovableByWindowBackground = true
        return window
    }
}

#Preview {
    UpdateSheet(update: AppVersion.mockUpdate)
}
