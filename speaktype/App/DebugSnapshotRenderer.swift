#if DEBUG
    import AppKit
    import SwiftUI

    /// Dev-only: `-uiSnapshotDir <folder>` renders screens to PNG files without ever showing a
    /// window or a Dock icon, then quits. Lets agents check UI without touching the screen.
    /// Runs on the Debug bundle id, so it only reads and writes the dev preferences and the
    /// dev Keychain service; the fake keys it adds are removed before it quits.
    @MainActor
    enum DebugSnapshotRenderer {
        /// Async work never runs during a snapshot (we render inside app launch), so views
        /// that normally load in the background read synchronously while this is set.
        private(set) static var isActive = false

        static func runIfRequested() -> Bool {
            guard let dir = UserDefaults.standard.string(forKey: "uiSnapshotDir"), !dir.isEmpty else { return false }
            isActive = true
            AppFonts.register()
            NSApp.setActivationPolicy(.prohibited)
            let out = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            WritingPolishUserDefaults.registerDefaults(in: .standard)
            TranscriptionModeUserDefaults.registerDefaults()
            UserDefaults.standard.register(defaults: ["showDockIcon": true])
            let defaults = UserDefaults.standard
            // Built at runtime so they never look like real keys to secret scanners.
            let filler = String(repeating: "x", count: 40)
            let fakeKeys: [AIProvider: String] = [
                .openRouter: ["sk", "or", "v1", "FAKE" + filler + "3fa9"].joined(separator: "-"),
                .anthropic: ["sk", "ant", "FAKE" + filler + "7b2c"].joined(separator: "-"),
            ]
            defer {
                for provider in fakeKeys.keys { RemoteAPIKeyStore.delete(account: provider.keychainAccount) }
            }

            // The dictation pill: listening, and listening while the mic can't be heard.
            for (name, warning) in [("pill-listening", false), ("pill-cant-hear", true)] {
                snapshot(
                    MiniRecorderView.listeningPreview(micWarning: warning)
                        .background(Color(white: 0.55)),
                    name: name, size: MiniRecorderView.canvasSize, dark: true, out: out)
            }
            if UserDefaults.standard.bool(forKey: "uiSnapshotPillsOnly") { return true }

            for dark in [false, true] {
                let suffix = dark ? "dark" : "light"

                // 1. Fresh install: nothing connected, everything on this Mac.
                for provider in AIProvider.allCases { RemoteAPIKeyStore.delete(account: provider.keychainAccount) }
                defaults.set(TranscriptionMode.localOnly.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)
                defaults.set(CleanupProvider.openRouter.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
                defaults.set(CleanupModel.defaultModelID, forKey: WritingPolishUserDefaults.cleanupModelKey)
                defaults.set(true, forKey: WritingPolishUserDefaults.enabledKey)
                page(.aiModels, "ai-empty-\(suffix)", dark: dark, out: out)

                // 2. Cloud set up: OpenRouter for speech, Claude direct for polish.
                for (provider, key) in fakeKeys {
                    let saved = RemoteAPIKeyStore.save(key, account: provider.keychainAccount)
                    print("snapshot: save \(provider.rawValue)=\(saved) hasKey=\(provider.hasKey)")
                }
                defaults.set(TranscriptionMode.remoteOnly.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)
                defaults.set(RemoteProvider.openRouter.rawValue, forKey: TranscriptionModeUserDefaults.remoteProviderKey)
                defaults.set("openai/gpt-transcribe", forKey: TranscriptionModeUserDefaults.remoteModelKey)
                defaults.set(true, forKey: TranscriptionModeUserDefaults.consentKey)
                defaults.set(CleanupProvider.anthropic.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
                defaults.set("claude-haiku-5-5", forKey: WritingPolishUserDefaults.cleanupModelKey)
                page(.aiModels, "ai-cloud-\(suffix)", dark: dark, out: out)
                page(.settings, "settings-\(suffix)", dark: dark, out: out)

                // Several spoken languages picked, and the picker itself.
                defaults.set(DictationHints.selection(for: ["sv", "en", "de"]), forKey: DictationHints.languageKey)
                page(.settings, "settings-languages-\(suffix)", dark: dark, out: out)
                snapshot(
                    SpokenLanguagePicker(selection: .constant(DictationHints.selection(for: ["sv", "en", "de"])))
                        .background(Color.bgCard),
                    name: "language-picker-\(suffix)", size: CGSize(width: 260, height: 360), dark: dark, out: out)
                defaults.removeObject(forKey: DictationHints.languageKey)

                // Every other main screen, as-is.
                for item in [SidebarItem.dashboard, .history, .statistics, .transcribeAudio] {
                    page(item, "\(item.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))-\(suffix)", dark: dark, out: out)
                }

                // 3. Typing a key, and a key the company refused.
                snapshot(
                    keyStates.frame(width: 700).padding(24),
                    name: "key-entry-\(suffix)", size: CGSize(width: 748, height: 420), dark: dark, out: out)

                // Whole window with its frame: title bar and app share one colour.
                UserDefaults.standard.set(SidebarItem.settings.rawValue, forKey: "uiPreviewTab")
                windowShot(
                    ThemeProvider { MainView(initialSelection: .settings) },
                    name: "window-settings-\(suffix)", size: CGSize(width: 1100, height: 720), dark: dark, out: out)
                UserDefaults.standard.removeObject(forKey: "uiPreviewTab")
                windowShot(
                    ThemeProvider { OnboardingView(initialStep: .permissions) },
                    name: "window-onboarding-\(suffix)", size: CGSize(width: 1000, height: 720), dark: dark, out: out)

                // 4. First-run setup, every step (cloud shows the fake OpenRouter key).
                let setup: [(String, OnboardingView.Step, OnboardingPreview?)] = [
                    ("permissions", .permissions, nil),
                    ("voice-local", .voice, nil),
                    ("voice-cloud", .voice, nil),
                    ("test", .test, nil),
                    ("test-heard", .test, OnboardingPreview(heard: "Hey Sara, can we move lunch to Thursday?")),
                ]
                for (stepName, step, preview) in setup {
                    let mode: TranscriptionMode = stepName == "voice-cloud" ? .remoteOnly : .localOnly
                    defaults.set(mode.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)
                    snapshot(
                        ThemeProvider { OnboardingView(initialStep: step, preview: preview) },
                        name: "onboarding-\(stepName)-\(suffix)", size: CGSize(width: 1000, height: 720),
                        dark: dark, out: out)
                }
                defaults.set(TranscriptionMode.localOnly.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)

                humProShots(suffix: suffix, dark: dark, out: out)
            }
            return true
        }

        // MARK: Hum Pro (account, Hum Cloud, upgrade sheet, sync)

        private static func profile(
            plan: HumAccountProfile.Plan, used: Double, limit: Double, notice: HumAccountProfile.Notice? = nil,
            interval: HumAccountProfile.Interval? = .month, method: String = "apple"
        ) -> HumAccountProfile {
            let calendar = Calendar(identifier: .gregorian)
            let jan3 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 12))!
            let jan10 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 12))!
            return HumAccountProfile(
                email: "anna@example.com", signInMethod: method, plan: plan,
                interval: plan == .trial || plan == .free ? nil : interval,
                periodEnd: plan == .grace ? jan10 : jan3,
                trialEndsAt: plan == .trial ? Date().addingTimeInterval(8.5 * 86_400) : nil,
                usage: .init(usedSeconds: used, limitSeconds: limit, resetsAt: jan3),
                notice: notice, syncEnabled: plan == .pro)
        }

        private static func humProShots(suffix: String, dark: Bool, out: URL) {
            let defaults = UserDefaults.standard
            let pro = profile(plan: .pro, used: 22_320, limit: 54_000)
            let states: [(String, HumAccountProfile?, HumAccount.SignInProblem?, Bool, HumSync.Status?, Bool)] = [
                ("signed-out", nil, nil, false, nil, false),
                ("signed-out-cancelled", nil, .cancelled, false, nil, false),
                ("signed-out-failed", nil, .failed, false, nil, false),
                ("trial", profile(plan: .trial, used: 2_880, limit: 5_400), nil, false, nil, false),
                ("pro", pro, nil, false, .synced(Date().addingTimeInterval(-120)), false),
                ("pro-yearly", profile(plan: .pro, used: 3_000, limit: 54_000, interval: .year, method: "google"),
                 nil, false, .idle, true),
                ("sync-first-choice", pro, nil, false, .needsFirstChoice, false),
                ("quota-reached", profile(plan: .pro, used: 54_000, limit: 54_000, notice: .quotaReached), nil, false, .idle, false),
                ("trial-over", profile(plan: .free, used: 5_400, limit: 5_400, notice: .trialOver, method: "email"), nil, false, nil, false),
                ("payment-failed", profile(plan: .grace, used: 7_200, limit: 54_000, notice: .paymentFailed), nil, false, .idle, false),
                ("pro-ended", profile(plan: .free, used: 0, limit: 0, notice: .proEnded), nil, false, nil, false),
                ("unreachable", pro, nil, true, .idle, false),
                ("free-signed-in", profile(plan: .free, used: 0, limit: 0, method: "google"), nil, false, nil, false),
                ("history-off-synced", pro, nil, false, .synced(Date().addingTimeInterval(-120)), false),
            ]
            for (name, profile, problem, unreachable, syncStatus, history) in states {
                let account = HumAccount.preview(profile: profile, problem: problem, unreachable: unreachable)
                let sync = HumSync(isEligible: { false })
                if let syncStatus {
                    sync.setPreviewStatus(syncStatus, history: history, syncedHistory: name == "history-off-synced")
                }
                snapshot(
                    AccountSection(account: account, sync: sync).frame(width: 712).padding(24),
                    name: "account-\(name)-\(suffix)", size: CGSize(width: 760, height: 560), dark: dark, out: out)
            }

            // The whole Settings page with Pro active (frame 1).
            let proAccount = HumAccount.preview(profile: pro)
            snapshot(
                SettingsView(account: proAccount),
                name: "settings-pro-\(suffix)", size: CGSize(width: 1200, height: 1700), dark: dark, out: out)

            // Upgrade sheet (frame 4): signed out (trial offer), and signed in on the free plan.
            snapshot(
                UpgradeSheet(account: HumAccount.preview(profile: nil)) { _ in },
                name: "upgrade-sheet-\(suffix)", size: CGSize(width: 400, height: 330), dark: dark, out: out)
            snapshot(
                UpgradeSheet(account: HumAccount.preview(profile: profile(plan: .free, used: 0, limit: 0, notice: .trialOver)),
                             previewInterval: .year) { _ in },
                name: "upgrade-sheet-get-pro-\(suffix)", size: CGSize(width: 400, height: 330), dark: dark, out: out)

            // AI Models with Hum Cloud chosen by a Pro user (frame 3, selected).
            defaults.set(TranscriptionMode.remoteOnly.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)
            defaults.set(RemoteProvider.humCloud.rawValue, forKey: TranscriptionModeUserDefaults.remoteProviderKey)
            defaults.set(RemoteTranscriptionModel.humCloudID, forKey: TranscriptionModeUserDefaults.remoteModelKey)
            defaults.set(CleanupProvider.humCloud.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
            defaults.set(true, forKey: TranscriptionModeUserDefaults.consentKey)
            let cloudAccount = HumAccount.preview(profile: pro)
            HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true)
            snapshot(
                AIModelsView(account: cloudAccount),
                name: "ai-hum-cloud-\(suffix)", size: CGSize(width: 1200, height: 3000), dark: dark, out: out)

            // Setup: "No key? Try Hum Cloud free", before and after choosing it.
            for (stepName, account) in [("free", HumAccount.preview(profile: nil)), ("ready", cloudAccount)] {
                if stepName == "free" {
                    defaults.removeObject(forKey: TranscriptionModeUserDefaults.remoteProviderKey)
                } else {
                    defaults.set(RemoteProvider.humCloud.rawValue, forKey: TranscriptionModeUserDefaults.remoteProviderKey)
                    HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true)
                }
                snapshot(
                    ThemeProvider { OnboardingView(initialStep: .voice, preview: OnboardingPreview(account: account)) },
                    name: "onboarding-hum-cloud-\(stepName)-\(suffix)", size: CGSize(width: 1000, height: 820),
                    dark: dark, out: out)
            }
            HumCloudAccess.state = .init()
            defaults.set(TranscriptionMode.localOnly.rawValue, forKey: TranscriptionModeUserDefaults.modeKey)
            defaults.set(RemoteProvider.openRouter.rawValue, forKey: TranscriptionModeUserDefaults.remoteProviderKey)
            defaults.set("openai/gpt-transcribe", forKey: TranscriptionModeUserDefaults.remoteModelKey)
            defaults.set(CleanupProvider.openRouter.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
        }

        private static var keyStates: some View {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 0) {
                    APIKeyRow(provider: .openAI, expanded: .constant(.openAI))
                    RowDivider().padding(.leading, 56)
                    APIKeyRow(provider: .anthropic, expanded: .constant(nil))
                    RowDivider().padding(.leading, 56)
                    APIKeyRow(provider: .gemini, expanded: .constant(nil))
                }
                .themedCard(padding: 0)
                APIKeyEntry(provider: .gemini, previewState: .rejected, previewKey: "AIzaSyB-not-a-real-key")
                    .padding(16)
                    .themedCard(padding: 0)
            }
        }

        /// The whole window as the user sees it: hidden title bar, traffic lights over the
        /// sidebar, captured from the window frame so the buttons are included.
        static func windowShot<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, out: URL) {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view
                .environment(\.colorScheme, dark ? .dark : .light)
                .tint(Color.controlTint))
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = appearance
            NSApp.appearance = appearance
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -40_000, y: -40_000))
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            // Layer-backed scroll content only draws after a real display pass.
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard let frame = window.contentView?.superview else { return }
            frame.layoutSubtreeIfNeeded()
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: out.appendingPathComponent("\(name).png"))
            }
            window.orderOut(nil)
            window.contentView = nil
        }

        private static func page(_ item: SidebarItem, _ name: String, dark: Bool, out: URL) {
            UserDefaults.standard.set(item.rawValue, forKey: "uiPreviewTab")
            defer { UserDefaults.standard.removeObject(forKey: "uiPreviewTab") }
            snapshot(
                ThemeProvider { MainView(initialSelection: item) },
                name: name, size: CGSize(width: 1200, height: item == .aiModels ? 3000 : 1500), dark: dark, out: out)
        }

        private static func snapshot<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, out: URL) {
            let root = view
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Color.bgContent)
                .environment(\.colorScheme, dark ? .dark : .light)
                .tint(Color.controlTint)
            let host = NSHostingView(rootView: root)
            host.frame = CGRect(origin: .zero, size: size)
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.appearance = appearance
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = appearance
            NSApp.appearance = appearance
            window.contentView = host
            // Far off any screen: never visible, but in a window list so onAppear runs.
            window.setFrameOrigin(NSPoint(x: -40_000, y: -40_000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            // Let onAppear tasks (Keychain reads, model scans) finish and redraw.
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: out.appendingPathComponent("\(name).png"))
            }
            window.orderOut(nil)
            window.contentView = nil
        }
    }
#endif
