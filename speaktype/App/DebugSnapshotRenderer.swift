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
            if defaults.bool(forKey: "uiSnapshotUpdate") {
                for dark in [false, true] { updateWindow(dark: dark, out: out) }
                return true
            }
            if defaults.bool(forKey: "uiSnapshotRename") {
                for dark in [false, true] {
                    capture(UpdateSheet.makeWindow(RenameNotice(close: {})),
                            name: dark ? "rename-dark" : "rename-light", dark: dark, out: out)
                }
                return true
            }
            if defaults.bool(forKey: "uiSnapshotPaste") {
                for dark in [false, true] {
                    snapshot(MiniRecorderView.pastePreview().background(Color(white: dark ? 0.1 : 0.96)),
                             name: dark ? "paste-dark" : "paste-light", size: MiniRecorderView.canvasSize,
                             dark: dark, out: out)
                }
                return true
            }
            if defaults.bool(forKey: "uiSnapshotRecovery") {
                let history = HistoryService.shared
                let deadline = Date().addingTimeInterval(10)
                while !history.hasLoaded, Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                }
                var item = HistoryItem(id: UUID(), date: .now, transcript: "", duration: 172.53,
                    audioFileURL: out.appendingPathComponent("sample.wav"),
                    failureReason: "Recording saved — retry to transcribe", recordingLanguage: "sv")
                item.prepareForDisplay(audioExists: true)
                var failed = HistoryItem(id: UUID(), date: .now, transcript: "", duration: 32,
                    audioFileURL: item.audioFileURL, failureReason: "Invalid or expired API key.", recordingLanguage: "sv")
                failed.prepareForDisplay(audioExists: true)
                for dark in [false, true] {
                    let suffix = dark ? "dark" : "light"
                    history.showPreviewItems([item, failed], processing: [item.id])
                    var ready = item
                    ready.failureReason = nil
                    ready.transcript = "Vi ses på torsdag klockan tio. Jag tar med ritningarna."
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                        history.showPreviewItems([ready, failed])
                    }
                    snapshot(RecoveryRows(), name: "working-\(suffix)", size: .init(width: 580, height: 165),
                        dark: dark, out: out, secondName: "ready-\(suffix)")
                }
                return true
            }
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

            // Let History finish loading first, so light and dark show the same items and
            // preview items can never be merged into saved history. The Debug app's own data
            // only: bundle com.ludvighedin.speaktype.dev, folder SpeakType-Development.
            let history = HistoryService.shared
            let loadDeadline = Date().addingTimeInterval(15)
            while !history.hasLoaded, Date() < loadDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            print("snapshot: history loaded=\(history.hasLoaded) items=\(history.items.count)")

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

                // 5. Meetings page, meeting page and the Dashboard's next meeting (fake data,
                // shown in memory only; nothing is saved).
                meetingScreens(suffix: suffix, dark: dark, out: out)
            }
            return true
        }

        // MARK: - Software Update window

        private static func updateWindow(dark: Bool, out: URL) {
            let suffix = dark ? "dark" : "light"
            let service = UpdateService.shared
            func update(_ body: String) -> AppVersion {
                AppVersion(version: "1.0.56", buildNumber: "0", releaseNotes: AppVersion.notes(fromMarkdown: body),
                           downloadURL: "", isRequired: false, releaseDate: .now)
            }
            let short = update("- Recorder waveform moves with every microphone")
            let long = update("""
                - **Meetings page.** Your recorded meetings get their own page: upcoming meetings from the calendars on this Mac, past meetings by day, folders and search. "Join and record" opens the call and starts recording.
                - **Meeting page.** Summary, transcript and your own notes for each meeting. Rename it, move it to a folder, export it as Markdown, or delete it.
                - **Summaries with Ollama.** "Write summary" now works with a local Ollama model too, including long meetings.
                - **Next meeting on the Dashboard**, when one starts within 12 hours. Calendar access is asked only when you choose it, and shows under Settings › Permissions.
                """)
            func shot(_ name: String, _ version: AppVersion) {
                capture(UpdateSheet.makeWindow(UpdateSheet(update: version)),
                        name: "update-\(name)-\(suffix)", dark: dark, out: out)
            }
            service.showPreview()
            shot("short", short)
            shot("long", long)
            shot("no-notes", update(""))
            UserDefaults.standard.set(true, forKey: UpdateService.autoInstallKey)
            shot("auto-on", short)
            UserDefaults.standard.removeObject(forKey: UpdateService.autoInstallKey)
            service.showPreview(phase: "Downloading", status: "12.4 MB of 31 MB • 8.2 MB/s", progress: 0.32)
            shot("installing", short)
            service.showPreview(error: "The downloaded update failed verification.")
            shot("error", short)
            service.showPreview()
            page(.settings, "settings-\(suffix)", dark: dark, out: out)
        }

        // MARK: - Meetings

        private static func meetingScreens(suffix: String, dark: Bool, out: URL) {
            let fake = MeetingPreviewData(now: .now)
            let history = HistoryService.shared
            let calendar = CalendarService.shared
            let store = MeetingStore.shared
            // Put back exactly what History showed, so the next pass (dark after light) draws
            // the other screens with the same data. Only memory changes; nothing is saved.
            let savedItems = history.items
            let savedProcessing = history.retryingItemIDs
            defer {
                MeetingsView.preview = nil
                history.showPreviewItems(savedItems, processing: savedProcessing)
                calendar.showPreview(access: .notDetermined, upcoming: [])
                store.showPreview(folders: [], notes: [:], summaries: [:])
                MeetingRecorder.shared.showPreviewRecording(details: nil, started: nil)
            }
            store.showPreview(folders: fake.folders, notes: fake.notes, summaries: fake.summaries)
            history.showPreviewItems(fake.past, processing: [fake.processingID])

            func meetings(_ name: String, _ preview: MeetingsView.Preview) {
                MeetingsView.preview = preview
                page(.meetings, "meetings-\(name)-\(suffix)", dark: dark, out: out)
            }

            // Calendar not allowed yet.
            meetings("calendar-not-allowed", .init(tab: .upcoming))

            // Calendar allowed.
            calendar.showPreview(access: .allowed, upcoming: fake.upcoming)
            meetings("upcoming", .init(tab: .upcoming))
            page(.dashboard, "dashboard-next-meeting-\(suffix)", dark: dark, out: out)
            MeetingRecorder.shared.showPreviewRecording(
                details: fake.upcoming.first?.details, started: Date().addingTimeInterval(-754))
            meetings("recording-now", .init(tab: .upcoming))
            MeetingRecorder.shared.showPreviewRecording(details: nil, started: nil)
            meetings("past", .init(tab: .past))
            meetings("folders", .init(tab: .folders))
            meetings("folder-open", .init(tab: .folders, openFolder: "Hum"))

            // The meeting page, every tab and state.
            meetings("meeting-summary", .init(tab: .past, openMeetingID: fake.pricingID, detailTab: .summary))
            meetings("meeting-transcript", .init(tab: .past, openMeetingID: fake.pricingID, detailTab: .transcript))
            meetings("meeting-notes", .init(tab: .past, openMeetingID: fake.pricingID, detailTab: .notes))
            meetings("meeting-no-summary", .init(tab: .past, openMeetingID: fake.kickoffID, detailTab: .summary))
            meetings("meeting-processing", .init(tab: .past, openMeetingID: fake.processingID, detailTab: .transcript))
            meetings("meeting-failed", .init(tab: .past, openMeetingID: fake.failedID, detailTab: .transcript))

            // Nothing on the calendar and nothing recorded yet.
            calendar.showPreview(access: .allowed, upcoming: [])
            history.showPreviewItems([])
            meetings("no-upcoming", .init(tab: .upcoming))
            meetings("no-past", .init(tab: .past))
            page(.dashboard, "dashboard-no-meeting-\(suffix)", dark: dark, out: out)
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
            let host = NSHostingView(rootView: view
                .environment(\.colorScheme, dark ? .dark : .light)
                .tint(Color.controlTint))
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentView = host
            capture(window, name: name, dark: dark, out: out)
        }

        private static func capture(_ window: NSWindow, name: String, dark: Bool, out: URL) {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.appearance = appearance
            NSApp.appearance = appearance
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

        private struct RecoveryRows: View {
            @ObservedObject var history = HistoryService.shared
            var body: some View {
                VStack(spacing: 0) {
                    ForEach(Array(history.items.enumerated()), id: \.element.id) { index, item in
                        RecentTranscriptionRow(item: item, processing: history.retryingItemIDs.contains(item.id))
                        if index == 0 { RowDivider().padding(.horizontal, 16) }
                    }
                }.themedCard(padding: 0).padding(10)
            }
        }

        private static func snapshot<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, out: URL, secondName: String? = nil) {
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
            if let secondName {
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(secondName).png"))
            }
            window.orderOut(nil)
            window.contentView = nil
        }
    }
#endif
