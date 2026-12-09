import AppKit
import AVFoundation
import SwiftUI

/// First-run setup: permissions, how Hum hears you (this Mac or your own API key),
/// and a live test. Every step can be skipped; everything can be changed later.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case permissions, voice, test
    }

    @AppStorage("hasCompletedOnboarding") var hasCompletedOnboarding: Bool = false
    @State private var step: Step
    @State private var canContinue = false
    /// Dev snapshots only.
    private let preview: OnboardingPreview?

    init(initialStep: Step = .permissions, preview: OnboardingPreview? = nil) {
        _step = State(initialValue: initialStep)
        self.preview = preview
    }

    var body: some View {
        ZStack {
            Color.bgApp.ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    page
                        .id(step)
                        .transition(.opacity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomBar
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 640, minHeight: 600)
        .animation(.easeInOut(duration: 0.25), value: step)
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .permissions:
            OnboardingPermissionsStep(canContinue: $canContinue)
        case .voice:
            OnboardingVoiceStep(canContinue: $canContinue, preview: preview, account: preview?.account ?? .shared)
        case .test:
            OnboardingTestStep(goToPermissions: { go(to: .permissions) }, preview: preview)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if let back = Step(rawValue: step.rawValue - 1) {
                Button { go(to: back) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.app(size: 11, weight: .semibold))
                        Text("Back")
                    }
                }
                .buttonStyle(OnboardingTextButtonStyle())
            }

            Spacer()

            if step == .test {
                OnboardingPrimaryButton(title: "Start using Hum", action: completeOnboarding)
            } else {
                Button(step == .voice ? "Set up later" : "Skip for now") { advance() }
                    .buttonStyle(OnboardingTextButtonStyle())
                OnboardingPrimaryButton(title: "Continue", isEnabled: canContinue, action: advance)
            }
        }
        .overlay { StepDots(current: step.rawValue + 1, count: Step.allCases.count) }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func advance() {
        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) }
    }

    private func go(to next: Step) {
        canContinue = false
        step = next
    }

    func completeOnboarding() {
        withAnimation {
            hasCompletedOnboarding = true
        }
        Task(priority: .userInitiated) {
            await ModelDownloadService.shared.refreshDownloadedModels()
            await SelectedModelPreference.preloadSelectedModelIfDownloaded()
        }
    }
}

/// Dev-only knobs so offscreen snapshots can show each state.
struct OnboardingPreview {
    var heard: String? = nil
    var account: HumAccount? = nil
}

// MARK: - Shared pieces

private struct StepHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.app(size: 28, weight: .semibold))
                .tracking(-0.4)
                .foregroundStyle(Color.textPrimary)
            Text(subtitle)
                .font(.app(size: 15))
                .foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
        }
    }
}

/// One step's body: header, then content in a 520pt column, centred in the window.
private struct StepLayout<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                StepHeader(title: title, subtitle: subtitle)
                VStack(spacing: 16, content: content)
                    .frame(maxWidth: 520)
            }
            .padding(.horizontal, 40)
            .padding(.top, 72)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct StepDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...count, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(index == current ? Color.textPrimary : Color.textPrimary.opacity(0.15))
                    .frame(width: index == current ? 18 : 6, height: 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: current)
        .accessibilityElement()
        .accessibilityLabel("Step \(current) of \(count)")
    }
}

struct OnboardingPrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.app(size: 14, weight: .medium))
                .foregroundStyle(isEnabled ? Color.onAccent : Color.textMuted)
                .padding(.horizontal, 20)
                .frame(height: 36)
                .background(Capsule(style: .continuous).fill(isEnabled ? Color.accentBlue : Color.bgHover))
                .contentShape(Capsule())
        }
        .buttonStyle(.stPlain)
        .disabled(!isEnabled)
        .animation(.easeOut(duration: 0.15), value: isEnabled)
        .keyboardShortcut(.defaultAction)
    }
}

private struct OnboardingTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.app(size: 14, weight: .medium))
            .foregroundStyle(Color.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                Capsule(style: .continuous)
                    .fill(configuration.isPressed ? Color.bgHover : Color.clear)
            )
            .contentShape(Capsule())
            .modifier(ClickActionPointerCursorModifier())
    }
}

// MARK: - 1. Permissions

private struct OnboardingPermissionsStep: View {
    @Binding var canContinue: Bool
    @ObservedObject private var permissions = PermissionService.shared

    var body: some View {
        StepLayout(
            title: "Allow two things",
            subtitle: "Hum needs to hear you, and to type the text into the app you're in."
        ) {
            VStack(spacing: 0) {
                PermissionStepRow(
                    icon: "mic",
                    title: "Microphone",
                    detail: "So Hum can hear you while you hold the key",
                    isGranted: permissions.isMicGranted,
                    action: permissions.requestMicPermission
                )
                RowDivider().padding(.leading, 56)
                PermissionStepRow(
                    icon: "keyboard",
                    title: "Accessibility",
                    detail: "So Hum can type the text where your cursor is",
                    isGranted: permissions.isAccessibilityGranted,
                    action: permissions.requestAccessibilityPermission
                )
            }
            .themedCard(padding: 0)

            Text("Accessibility opens System Settings. Turn on Hum there, then come back.")
                .font(.app(size: 12))
                .foregroundStyle(Color.textMuted)
                .multilineTextAlignment(.center)
        }
        .onAppear { permissions.startObserving() }
        .onDisappear { permissions.stopObserving() }
        .onChange(of: permissions.arePermissionsGranted, initial: true) { _, granted in canContinue = granted }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permissions.refresh() }
        }
    }
}

private struct PermissionStepRow: View {
    let icon: String
    let title: String
    let detail: String
    let isGranted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.app(size: 15, weight: .medium))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.titleMedium)
                    .foregroundStyle(Color.textPrimary)
                Text(detail)
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
            }
            Spacer(minLength: 8)
            if isGranted {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentSuccess)
                    Text("Allowed")
                        .font(Typography.labelMedium)
                        .foregroundStyle(Color.textSecondary)
                }
            } else {
                Button("Allow", action: action)
                    .buttonStyle(.stAction)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 64)
        .animation(.easeOut(duration: 0.2), value: isGranted)
    }
}

// MARK: - 2. How Hum hears you

private struct OnboardingVoiceStep: View {
    @Binding var canContinue: Bool
    let preview: OnboardingPreview?
    @ObservedObject var account: HumAccount

    @ObservedObject private var downloadService = ModelDownloadService.shared
    @State private var showUpgrade = false
    @AppStorage(TranscriptionModeUserDefaults.modeKey) private var modeRaw = TranscriptionMode.localOnly.rawValue
    @AppStorage(TranscriptionModeUserDefaults.remoteProviderKey) private var providerRaw = ""
    @AppStorage(TranscriptionModeUserDefaults.remoteModelKey) private var remoteModelId = ""
    @AppStorage(TranscriptionModeUserDefaults.consentKey) private var consent = false
    @StateObject private var keys = ProviderKeyState()
    @State private var expanded: AIProvider?
    /// Consent this step turned on, so it can be taken back if the user ends up on this Mac.
    @State private var grantedConsent = false

    private static let cloudProviders: [AIProvider] = [.openAI, .gemini, .openRouter, .groq]

    private var usesCloud: Bool { TranscriptionMode(rawValue: modeRaw)?.canUseRemote ?? false }

    private var recommended: AIModel {
        AIModel.recommendedModel(forDeviceRAMGB: WhisperService.deviceRAMGB)
    }

    private var localReady: Bool {
        (downloadService.downloadProgress[recommended.variant] ?? 0) >= 1.0
    }

    private var connectedCloud: AIProvider? {
        Self.cloudProviders.first { keys.has($0) }
    }

    /// Hum Cloud is chosen and the account can use it.
    private var humCloudReady: Bool { providerRaw == RemoteProvider.humCloud.rawValue && account.canUseCloud }

    /// Picking Cloud and adding a key (or choosing Hum Cloud) is the consent; the line under
    /// the choices says where audio goes.
    private var cloudReady: Bool { connectedCloud != nil || humCloudReady }

    var body: some View {
        StepLayout(
            title: "How should Hum hear you?",
            subtitle: "Pick one. You can switch anytime in AI Models."
        ) {
            HStack(spacing: 12) {
                choice(
                    cloud: false, title: "On this Mac",
                    detail: "Private and free. Your voice never leaves your Mac.")
                choice(
                    cloud: true, title: "Cloud",
                    detail: "Use your own API key. Fast on any Mac.")
            }

            if usesCloud { cloudSetup } else { localSetup }
        }
        .onAppear {
            keys.refresh()
            Task { await downloadService.refreshDownloadedModels() }
        }
        .onDisappear {
            // Picked Cloud but left without a working key: stay on this Mac.
            if usesCloud && !cloudReady { modeRaw = TranscriptionMode.localOnly.rawValue }
            if !usesCloud && grantedConsent { consent = false }
            // Hum Cloud falls back to this Mac's model when it can't help, so make sure one exists.
            if usesCloud && humCloudReady { ensureLocalFallback() }
        }
        .sheet(isPresented: $showUpgrade) {
            UpgradeSheet(account: account) { activated in
                showUpgrade = false
                if activated { useHumCloud() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RemoteAPIKeyStore.didChangeNotification)) { _ in
            keys.refresh()
        }
        .onChange(of: keys.connected) { _, _ in applyCloudChoice() }
        .onChange(of: modeRaw) { _, _ in applyCloudChoice() }
        .onChange(of: isReady, initial: true) { _, ready in canContinue = ready }
    }

    private func choice(cloud: Bool, title: String, detail: String) -> some View {
        let selected = usesCloud == cloud
        return Button {
            withAnimation(.easeOut(duration: 0.2)) {
                modeRaw = (cloud ? TranscriptionMode.remoteOnly : .localOnly).rawValue
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                AppRadioDot(isSelected: selected)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typography.titleMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text(detail)
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.bgCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.controlAccent : Color.border.opacity(0.6),
                                  lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.stPlain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: On this Mac

    private var localSetup: some View {
        let variant = recommended.variant
        let progress = downloadService.downloadProgress[variant] ?? 0
        let loading = downloadService.isDownloading[variant] == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(recommended.name)
                        .font(Typography.titleMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text("\(recommended.size) · Best match for your Mac")
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: 8)
                if localReady {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentSuccess)
                        Text("Ready").font(Typography.labelMedium).foregroundStyle(Color.textSecondary)
                    }
                } else if loading {
                    Text("\(Int(progress * 100))%")
                        .font(Typography.labelMedium.monospacedDigit())
                        .foregroundStyle(Color.textSecondary)
                } else {
                    Button("Download") { downloadService.downloadModel(variant: variant) }
                        .buttonStyle(.stAction)
                }
            }
            if loading && progress < 1 {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(Color.controlAccent)
                    .controlSize(.small)
            }
            if !loading && !localReady, let error = downloadService.downloadError[variant], !error.isEmpty {
                Text("The download stopped. Check your internet and try again.")
                    .font(Typography.caption)
                    .foregroundStyle(Color.accentError)
            }
        }
        .padding(16)
        .themedCard(padding: 0)
    }

    // MARK: Cloud

    private var cloudSetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            if HumBackend.isAvailable { humCloudOption }

            VStack(spacing: 0) {
                ForEach(Self.cloudProviders) { provider in
                    if provider != Self.cloudProviders.first { RowDivider().padding(.leading, 56) }
                    APIKeyRow(provider: provider, expanded: $expanded)
                }
            }
            .themedCard(padding: 0)

            if humCloudReady {
                Text(SpeechToTextConsent.humCloud)
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
                    .transition(.opacity)
            } else if let connectedCloud {
                Text(Self.notice(for: connectedCloud))
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .tint(Color.controlAccent)
                    .padding(.leading, 4)
                    .transition(.opacity)
            } else {
                Text("Add a key from one company. It's checked right away.")
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .padding(.leading, 4)
            }
        }
    }

    /// "No key? Try Hum Cloud free": the upgrade sheet for a free user, straight on for Pro.
    private var humCloudOption: some View {
        HStack(spacing: 12) {
            Image("AppLogo")
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("No key? Try Hum Cloud free")
                        .font(Typography.titleMedium)
                        .foregroundStyle(Color.textPrimary)
                    HumBadge(text: "Pro", style: .info)
                }
                Text("Audio goes to OpenAI to be transcribed. Hum keeps nothing.")
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if humCloudReady {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentSuccess)
                    Text("Ready").font(Typography.labelMedium).foregroundStyle(Color.textSecondary)
                }
            } else {
                Button(account.needsUpgradeForCloud ? "Try free" : "Use Hum Cloud") {
                    if account.needsUpgradeForCloud { showUpgrade = true } else { useHumCloud() }
                }
                .buttonStyle(.stAction)
            }
        }
        .padding(16)
        .themedCard(padding: 0)
    }

    private func useHumCloud() {
        modeRaw = TranscriptionMode.remoteOnly.rawValue
        if !consent { consent = true; grantedConsent = true }
        HumCloudSelection.select { keys.has($0) }
        ensureLocalFallback()
    }

    private func ensureLocalFallback() {
        #if DEBUG
        if DebugSnapshotRenderer.isActive { return }
        #endif
        let variant = recommended.variant
        guard !localReady, downloadService.isDownloading[variant] != true else { return }
        if (UserDefaults.standard.string(forKey: SelectedModelPreference.storageKey) ?? "").isEmpty {
            UserDefaults.standard.set(variant, forKey: SelectedModelPreference.storageKey)
        }
        downloadService.downloadModel(variant: variant)
    }

    /// When a key lands, make it the speech-to-text engine, and the polish engine if polish
    /// has no working key yet.
    private func applyCloudChoice() {
        guard usesCloud, let provider = connectedCloud, let remote = RemoteProvider(provider) else { return }
        if !consent { consent = true; grantedConsent = true }
        let currentReady = RemoteProvider(rawValue: providerRaw).map { current in
            current.aiProvider.map { keys.has($0) } ?? account.canUseCloud
        } ?? false
        if !currentReady {
            providerRaw = remote.rawValue
            remoteModelId = RemoteTranscriptionModel.defaultModel(for: remote)?.id ?? ""
        }
        let defaults = UserDefaults.standard
        let currentPolish = defaults.string(forKey: WritingPolishUserDefaults.cleanupProviderKey)
            .flatMap(CleanupProvider.init(rawValue:))
        let polishHasKey = currentPolish?.aiProvider.map { keys.has($0) } ?? true
        if !polishHasKey, provider.canPolish, let cleanup = CleanupProvider(rawValue: provider.rawValue),
           let model = CleanupModel.models(for: cleanup).first {
            defaults.set(cleanup.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
            defaults.set(model.id, forKey: WritingPolishUserDefaults.cleanupModelKey)
        }
    }

    private var isReady: Bool { usesCloud ? cloudReady : localReady }

    /// "Your audio is sent to OpenAI to turn it into text. Privacy policy" (linked).
    private static func notice(for provider: AIProvider) -> AttributedString {
        let urls: [AIProvider: String] = [
            .openAI: "https://openai.com/policies/privacy-policy",
            .gemini: "https://policies.google.com/privacy",
            .openRouter: "https://openrouter.ai/privacy",
            .groq: "https://groq.com/privacy-policy",
        ]
        var text = AttributedString("Your audio is sent to \(provider.shortName) to turn it into text.")
        if let url = urls[provider].flatMap(URL.init(string:)) {
            var link = AttributedString("Privacy policy")
            link.link = url
            text += AttributedString(" ") + link
        }
        return text
    }
}

// MARK: - 3. Try it

private struct OnboardingTestStep: View {
    let goToPermissions: () -> Void
    let preview: OnboardingPreview?

    @ObservedObject private var permissions = PermissionService.shared
    @ObservedObject private var history = HistoryService.shared
    @AppStorage("selectedHotkey") private var selectedHotkey: HotkeyOption = .fn
    @AppStorage("recordingMode") private var recordingMode: Int = 0
    @State private var text = ""
    @State private var startedAt = Date()
    @State private var heard = false
    @State private var transcribing = false
    @State private var failure: String?

    /// The newest dictation made on this step. `HistoryItem` equality only compares ids, so
    /// the parts that change while it is transcribed are copied out to drive `onChange`.
    private struct Newest: Equatable {
        let text: String
        let failure: String?
        let working: Bool
    }

    private var newest: Newest? {
        guard let item = history.items.first, item.date >= startedAt, item.isMeeting != true else { return nil }
        return Newest(
            text: item.transcript, failure: item.failureReason,
            working: history.retryingItemIDs.contains(item.id))
    }
    @FocusState private var focused: Bool

    init(goToPermissions: @escaping () -> Void, preview: OnboardingPreview?) {
        self.goToPermissions = goToPermissions
        self.preview = preview
        if let heard = preview?.heard {
            _text = State(initialValue: heard)
            _heard = State(initialValue: true)
        }
    }

    private var keyLabel: String {
        selectedHotkey == .fn ? "fn" : selectedHotkey.configuredLabel
    }

    private var instruction: String {
        recordingMode == 0
            ? "Click the box below. Then hold \(keyLabel), say a sentence, and let go."
            : "Click the box below. Press \(keyLabel), say a sentence, and press it again."
    }

    var body: some View {
        StepLayout(title: "Try it", subtitle: instruction) {
            HStack(spacing: 8) {
                KeyCap(label: keyLabel, showsGlobe: selectedHotkey == .fn)
                Text(recordingMode == 0 ? "Hold to talk" : "Press to start and stop")
                    .font(Typography.labelMedium)
                    .foregroundStyle(Color.textSecondary)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.app(size: 15))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(12)
                if text.isEmpty {
                    Text("Your words show up here")
                        .font(.app(size: 15))
                        .foregroundStyle(Color.textMuted)
                        .padding(.horizontal, 17)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 120)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bgCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? Color.controlAccent : Color.border.opacity(0.6),
                                  lineWidth: focused ? 1.5 : 1)
            )

            status
        }
        .onAppear {
            startedAt = Date()
            if preview == nil { focused = true }
        }
        // Wait until the newest dictation has its text (or has really failed).
        .onChange(of: newest) { _, newest in
            guard let newest else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                if newest.failure == nil && !newest.text.isEmpty {
                    heard = true; transcribing = false; failure = nil
                    // If the paste went elsewhere, still show what Hum heard.
                    if text.isEmpty { text = newest.text }
                } else if newest.working {
                    transcribing = true; failure = nil
                } else if let reason = newest.failure {
                    failure = reason; transcribing = false; heard = false
                }
            }
        }
    }

    /// Stopped or silent recordings just need another go; other errors point back a step.
    private func failureMessage(_ reason: String) -> String {
        let cleaned = reason.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let retryOnly = ["Dictation stopped", "No speech detected"].contains(cleaned)
        return retryOnly
            ? "\(cleaned). Try again."
            : "\(cleaned). Try again, or go back and choose how Hum hears you."
    }

    @ViewBuilder private var status: some View {
        if transcribing && !heard {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Turning your words into text…")
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textSecondary)
                Spacer(minLength: 0)
            }
        } else if let failure, !heard {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.accentWarning)
                Text(failureMessage(failure))
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        } else if heard {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentSuccess)
                Text("It works. Use it the same way in any app.")
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textPrimary)
                Spacer(minLength: 0)
            }
            .transition(.opacity)
        } else if !permissions.arePermissionsGranted {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.accentWarning)
                Text("Hum still needs microphone and accessibility access.")
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textSecondary)
                Spacer(minLength: 8)
                Button("Allow access", action: goToPermissions)
                    .buttonStyle(.stSecondary)
            }
        } else if selectedHotkey == .fn {
            HStack(spacing: 8) {
                Text("Emoji picker pops up instead? Set \"Press 🌐 key to\" to \"Do Nothing\".")
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                Spacer(minLength: 8)
                Button("Open Keyboard Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.stSecondary)
            }
        }
    }
}

private struct KeyCap: View {
    let label: String
    let showsGlobe: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.app(size: 13, weight: .medium))
            if showsGlobe {
                Image(systemName: "globe")
                    .font(.app(size: 11))
            }
        }
        .foregroundStyle(Color.textPrimary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minWidth: 40, minHeight: 40, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.bgCard)
                .shadow(color: .black.opacity(0.12), radius: 0, y: 1.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.border.opacity(0.7), lineWidth: 1)
        )
    }
}

#Preview {
    OnboardingView()
}
