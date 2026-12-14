import AuthenticationServices
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var account: HumAccount
    @EnvironmentObject private var sync: HumSync
    @EnvironmentObject private var whisper: LocalWhisper
    @EnvironmentObject private var setup: SetupState
    @EnvironmentObject private var router: AppRouter
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var keyMessage: String?
    @State private var keysVersion = 0

    var body: some View {
        Page(title: "Settings") {
            accountBox
            speechBox
            Box(title: "You speak") {
                Button { router.settingsPath.append(.language) } label: {
                    NavRow(title: "Spoken language", value: Languages.summary(settings.language))
                }
                .buttonStyle(RowPress())
                RowDivider()
                Button { router.settingsPath.append(.dictionary) } label: {
                    NavRow(title: "Personal dictionary", value: dictionaryCount)
                }
                .buttonStyle(RowPress())
            }
            Box(title: "Writing polish",
                footer: "Fixes punctuation, removes ums and keeps your words. If it's slow, you get the raw text.") {
                SettingRow(title: "Polish") {
                    Toggle("Polish", isOn: $settings.polish).labelsHidden().tint(Hum.blue)
                }
                .disabled(!polishAvailable)
            }
            Box(title: "Meetings") {
                SettingRow(title: "Write a summary", subtitle: "When a meeting or file is written down.") {
                    Toggle("Write a summary", isOn: $settings.summarizeMeetings).labelsHidden().tint(Hum.blue)
                }
            }
            Box(title: "Keyboard") {
                Button { router.settingsPath.append(.keyboard) } label: {
                    NavRow(title: "Hum keyboard", value: setup.keyboardReady ? "On" : "Set up")
                }
                .buttonStyle(RowPress())
            }
            Text("Hum \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                .font(.humMeta).foregroundStyle(Hum.ink3)
                .frame(maxWidth: .infinity)
        }
        .onAppear { keysVersion += 1 }
    }

    private var dictionaryCount: String {
        let count = SettingsSync.words(in: settings.dictionary).count
        return count == 0 ? "None" : "\(count) \(count == 1 ? "word" : "words")"
    }

    private var polishAvailable: Bool {
        _ = keysVersion
        return !KeyStore.keyedProviders.isEmpty || account.hasCloudAccess
    }

    // MARK: - Account

    @ViewBuilder
    private var accountBox: some View {
        if account.isSignedIn {
            Box(title: "Hum account", footer: syncFooter) {
                SettingRow(title: account.me?.email ?? "Signed in", subtitle: account.me.map(planLine)) { EmptyView() }
                RowDivider()
                SettingRow(title: "Sync history", subtitle: "Dictations and meeting notes, on all your devices. Never audio.") {
                    Toggle("Sync history", isOn: Binding(get: { sync.historyEnabled },
                                                         set: { value in Task { await sync.setHistoryEnabled(value) } }))
                        .labelsHidden().tint(Hum.blue)
                }
                RowDivider()
                Button { Task { await sync.syncNow() } } label: {
                    HStack {
                        Text("Sync now").font(.inter(16, 500)).foregroundStyle(Hum.blue)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPress())
                .disabled(sync.status == .syncing)
                RowDivider()
                Button { Task { await account.signOut() } } label: {
                    HStack {
                        Text("Sign out").font(.inter(16, 500)).foregroundStyle(Hum.red)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPress())
            }
        } else {
            Box(title: "Hum account",
                footer: "Free. Keeps your settings, dictionary and history in step with your Mac. Hum works without an account too.") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Sign in with the same account as on your Mac.")
                        .font(.humBody).foregroundStyle(Hum.ink)
                    if let error = account.error {
                        Text(error).font(.humSmall).foregroundStyle(Hum.red)
                    }
                    Button {
                        Task { await signIn() }
                    } label: {
                        if account.phase == .signingIn { ProgressView().tint(Hum.onInk) } else { Text("Sign in") }
                    }
                    .buttonStyle(HumButtonStyle(kind: .primary, fullWidth: true))
                    .disabled(account.phase == .signingIn)
                }
                .padding(16)
            }
        }
    }

    private func planLine(_ me: HumMe) -> String {
        guard me.hasCloud || me.plan != "free", let usage = me.usage, usage.limitSeconds > 0 else { return me.planLabel }
        let used = Int((usage.usedSeconds / 60).rounded())
        let limit = Int((usage.limitSeconds / 60).rounded())
        return "\(me.planLabel) · \(used) of \(limit) min of Hum Cloud used"
    }

    private var syncFooter: String? {
        switch sync.status {
        case .syncing: return "Syncing…"
        case .synced(let date): return "Synced \(date.formatted(.relative(presentation: .named)))."
        case .failed(let message): return message
        case .idle: return nil
        }
    }

    private func signIn() async {
        let url = account.signInURL()
        do {
            let callback = try await webAuthentication.authenticate(using: url, callbackURLScheme: HumBackend.callbackScheme,
                                                                    preferredBrowserSession: .ephemeral)
            await account.finishSignIn(callback)
        } catch {
            account.signInCancelled()
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                account.error = "The sign-in page didn't open. Check that you're online and try again."
            }
        }
    }

    // MARK: - Speech to text

    private var speechBox: some View {
        let active = TranscriptionRouter.shared.activeRoute
        return Box(title: "Speech to text", footer: routeFooter(active)) {
            RouteRow(title: "Hum Cloud", subtitle: account.hasCloudAccess ? "Included in Hum Pro" : "Needs Hum Pro",
                     selected: settings.route == .humCloud, enabled: account.hasCloudAccess) {
                settings.route = .humCloud
            }
            RowDivider()
            RouteRow(title: "Your own key", subtitle: keySubtitle, selected: settings.route == .ownKey, enabled: true) {
                settings.route = .ownKey
            }
            if settings.route == .ownKey { keyRows }
            RowDivider()
            RouteRow(title: "On this iPhone", subtitle: "Free and private. Your voice never leaves your phone.",
                     selected: settings.route == .onDevice, enabled: LocalWhisper.isSupported) {
                settings.route = .onDevice
            }
            if settings.route == .onDevice { modelRows }
        }
        .id(keysVersion)
    }

    private func routeFooter(_ active: SpeechRoute?) -> String? {
        guard let active else {
            return settings.route == .onDevice ? "Download a model to start dictating." : "Choose one to start dictating."
        }
        guard active != settings.route else { return nil }
        switch active {
        case .humCloud: return "Using Hum Cloud until this one is ready."
        case .ownKey: return "Using your own key until this one is ready."
        case .onDevice: return "Using the model on this iPhone until this one is ready."
        }
    }

    private var keySubtitle: String {
        _ = keysVersion
        let keyed = KeyStore.keyedProviders
        return keyed.isEmpty ? "OpenRouter, OpenAI or Groq" : keyed.map(\.name).joined(separator: ", ")
    }

    @ViewBuilder
    private var keyRows: some View {
        ForEach(KeyStore.keyedProviders) { provider in
            RowDivider(inset: 52)
            HStack(spacing: 12) {
                Color.clear.frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.name).font(.humBody).foregroundStyle(Hum.ink)
                    Text(provider == settings.provider || KeyStore.keyedProviders.count == 1 ? "In use" : "Saved")
                        .font(.humMeta).foregroundStyle(Hum.ink2)
                }
                Spacer()
                Menu {
                    Button("Use this key", systemImage: "checkmark") { settings.provider = provider }
                    Button("Remove key", systemImage: "trash", role: .destructive) {
                        KeyStore.delete(provider)
                        keysVersion += 1
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Hum.ink2)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("\(provider.name) key options")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
        }
        RowDivider(inset: 52)
        HStack(spacing: 12) {
            Color.clear.frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Button("Paste a key") { pasteKey() }
                    .font(.inter(16, 500)).foregroundStyle(Hum.blue)
                Text(keyMessage ?? "Copy your API key, then tap here. It stays on this iPhone.")
                    .font(.humMeta).foregroundStyle(keyMessage == nil ? Hum.ink2 : Hum.red)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func pasteKey() {
        guard let text = UIPasteboard.general.string, let provider = KeyStore.save(text) else {
            keyMessage = "That isn't an OpenRouter, OpenAI or Groq key. Copy the key, then try again."
            return
        }
        keyMessage = nil
        settings.provider = provider
        keysVersion += 1
        setup.refresh()
    }

    @ViewBuilder
    private var modelRows: some View {
        ForEach(LocalModels.all) { model in
            RowDivider(inset: 52)
            LocalModelRow(model: model)
        }
    }
}

/// One way to write speech down, chosen with a blue radio.
private struct RouteRow: View {
    let title: String
    let subtitle: String
    let selected: Bool
    let enabled: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                RadioDot(on: selected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.humBody).foregroundStyle(Hum.ink)
                    Text(subtitle).font(.humMeta).foregroundStyle(Hum.ink2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RadioDot: View {
    let on: Bool
    var body: some View {
        ZStack {
            Circle().strokeBorder(on ? Hum.blue : Hum.ink3, lineWidth: on ? 6 : 1.5)
        }
        .frame(width: 22, height: 22)
        .animation(Hum.animation, value: on)
    }
}

private struct LocalModelRow: View {
    let model: LocalModel
    @EnvironmentObject private var whisper: LocalWhisper
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var setup: SetupState

    private var inUse: Bool { settings.localModel == model.id && whisper.isReady(model.id) }

    var body: some View {
        HStack(spacing: 12) {
            // Indented under "On this iPhone", like the key rows under "Your own key"; the
            // model in use has its check in that column.
            Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Hum.blue)
                .opacity(inUse ? 1 : 0)
                .frame(width: 24)
                .accessibilityHidden(!inUse)
                .accessibilityLabel("In use")
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.humBody).foregroundStyle(Hum.ink)
                Text(detail).font(.humMeta).foregroundStyle(whisper.failures[model.id] == nil ? Hum.ink2 : Hum.red)
                if let progress = whisper.progress[model.id] {
                    ProgressView(value: progress).tint(Hum.blue).padding(.top, 4)
                }
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        // A downloaded model is chosen by tapping anywhere on its row.
        .onTapGesture { if whisper.isReady(model.id) { settings.localModel = model.id } }
        .onChange(of: whisper.downloaded) { _, downloaded in
            // The first model downloaded becomes the one in use.
            if downloaded.contains(model.id), !whisper.isReady(settings.localModel) { settings.localModel = model.id }
            setup.refresh()
        }
    }

    private var detail: String {
        if let failure = whisper.failures[model.id] { return failure }
        if whisper.isDownloading(model.id) {
            let percent = Int(((whisper.progress[model.id] ?? 0) * 100).rounded())
            return "Downloading · \(percent)% of \(model.sizeLabel)"
        }
        return "\(model.note) · \(model.sizeLabel)"
    }

    @ViewBuilder
    private var action: some View {
        if whisper.isDownloading(model.id) {
            Button("Cancel") { whisper.cancel(model.id) }.font(.inter(15, 500)).foregroundStyle(Hum.ink2)
        } else if whisper.isReady(model.id) {
            Menu {
                Button("Delete model", systemImage: "trash", role: .destructive) { whisper.delete(model.id) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Hum.ink2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("\(model.name) options")
        } else {
            Button("Download") { whisper.download(model.id) }.font(.inter(15, 500)).foregroundStyle(Hum.blue)
        }
    }
}

// MARK: - Language

struct LanguageView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Page(title: "Spoken language") {
            Box(footer: "Hum picks the one you speak. Choose one language for the most accurate result.") {
                Button { settings.language = "" } label: {
                    HStack(spacing: 12) {
                        Text("Detect automatically").font(.humBody).foregroundStyle(Hum.ink)
                        Spacer()
                        if selected.isEmpty { Image(systemName: "checkmark").foregroundStyle(Hum.blue) }
                    }
                    .padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
                }
                .buttonStyle(RowPress())
                ForEach(Languages.all, id: \.code) { language in
                    RowDivider()
                    Button { toggle(language.code) } label: {
                        HStack(spacing: 12) {
                            Text(language.name).font(.humBody).foregroundStyle(Hum.ink)
                            Spacer()
                            if selected.contains(language.code) {
                                Image(systemName: "checkmark").foregroundStyle(Hum.blue)
                            }
                        }
                        .padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(RowPress())
                    .accessibilityAddTraits(selected.contains(language.code) ? .isSelected : [])
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var selected: [String] { DictationHints.languages(settings.language) }

    private func toggle(_ code: String) {
        var codes = selected
        if let index = codes.firstIndex(of: code) { codes.remove(at: index) } else { codes.append(code) }
        settings.language = codes.joined(separator: ",")
    }
}

// MARK: - Dictionary

struct DictionaryView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var draft = ""
    /// What the draft started from; only the user's own changes are saved.
    @State private var base = ""
    @FocusState private var focused: Bool

    var body: some View {
        Page(title: "Personal dictionary") {
            Text("Names and words it should spell your way, one per line.")
                .font(.humSmall).foregroundStyle(Hum.ink2)
            TextEditor(text: $draft)
                .font(.humBody)
                .foregroundStyle(Hum.ink)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(minHeight: 280)
                .padding(8)
                .background(Hum.box, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            draft = settings.dictionary
            base = draft
        }
        // Words that arrive from the Mac show up unless the user is changing the list.
        .onChange(of: settings.dictionary) { _, new in
            if draft == base {
                draft = new
                base = new
            }
        }
        .task(id: draft) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            save()
        }
        .onDisappear(perform: save)
        .toolbar {
            if focused {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { focused = false } }
            }
        }
    }

    private func save() {
        guard draft != base else { return }
        base = draft
        if draft != settings.dictionary { settings.dictionary = draft }
    }
}

// MARK: - Keyboard

struct KeyboardSetupView: View {
    @EnvironmentObject private var setup: SetupState

    var body: some View {
        Page(title: "Hum keyboard") {
            Box(title: "Setup", footer: "Settings opens on Hum. Tap Keyboards, turn on Hum and Allow Full Access. Full Access lets Hum share dictations and reactions with the keyboard. Typing suggestions stay on this iPhone.") {
                SetupRows()
            }
            ReactionSetup()
            Box(title: "How it works") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap the microphone on the Hum keyboard in any app. Hum opens for a moment, then you go back and talk.")
                    Text("After that the microphone stays on for 30 minutes, so the next dictation starts right away.")
                }
                .font(.humSmall).foregroundStyle(Hum.ink)
                .padding(16)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { setup.refresh() }
    }
}
