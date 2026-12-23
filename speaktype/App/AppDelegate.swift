import AppKit
import Combine
import KeyboardShortcuts
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    let keyboardFocusVisibility = KeyboardFocusVisibility()
    private var miniRecorderController: MiniRecorderWindowController?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var hotkeyEventTap: CFMachPort?
    private var hotkeyEventTapSource: CFRunLoopSource?
    var isHotkeyPressed = false
    private var cancellables = Set<AnyCancellable>()
    private var lastHandledHotkeyTimestamp: TimeInterval = 0
    private var lastHandledHotkeyPressedState = false
    private var globalKeyDownMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var globalKeyUpMonitor: Any?
    private var localKeyUpMonitor: Any?
    private var scheduledUpdateChecks: Task<Void, Never>?
    private weak var updateWindow: NSWindow?
    private weak var renameWindow: NSWindow?
    private var wasQuietAtLastCheck = false
    /// Last app other than SpeakType that was frontmost — the target for "Paste last
    /// transcript", since opening the menu bar window can make SpeakType frontmost.
    private var lastExternalApp: NSRunningApplication?
    /// Toggle mode: the hotkey press being held started a recording (see keyDown handling).
    private var pressStartedRecording = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if AppStorageIsolation.isUnitTestHost { return }
        #if DEBUG
        if DebugSnapshotRenderer.runIfRequested() { exit(0) }
        #endif
        #if !DEBUG
        // One-time move from SpeakType.app to Hum.app. Quit before any UI or data work;
        // the new copy opens as soon as this process is gone.
        if UpdateService.moveToCurrentNameIfNeeded() { exit(0) }
        #endif

        // Register background-mode defaults before any UI is built so the activation policy
        // (Dock icon vs. background agent) is correct on the very first frame — no Dock flash.
        // The Dock icon is on by default: Hum is a real app you can see is running. "Run in
        // background" in Settings hides it for people who want a menu-bar-only app.
        UserDefaults.standard.register(defaults: [
            "showDockIcon": true,
            "launchAtLogin": true,
            "autoUpdate": true,
        ])

        // Reachability invariant: never leave the app with no Dock icon AND no menu bar icon,
        // or it becomes impossible to reopen. Covers existing users who had disabled the menu
        // bar icon before background mode existed.
        let showDock = UserDefaults.standard.bool(forKey: "showDockIcon")
        let showMenuBar = UserDefaults.standard.object(forKey: "showMenuBarIcon") as? Bool ?? true
        if !showDock && !showMenuBar {
            UserDefaults.standard.set(true, forKey: "showMenuBarIcon")
        }

        applyActivationPolicy()

        // Revert to a background agent when the user closes the dashboard window.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppStorageIsolation.isUnitTestHost { return }
        keyboardFocusVisibility.startMonitoring()
        miniRecorderController = MiniRecorderWindowController(
            keyboardFocusVisibility: keyboardFocusVisibility
        )
        KeyboardShortcuts.onKeyUp(for: .toggleMeeting) { [weak self] in self?.miniRecorderController?.toggleMeeting() }
        NotificationCenter.default.publisher(for: .meetingToggleRequested)
            .sink { [weak self] note in
                // Meetings page "Join and record" sends the calendar event's details along.
                self?.miniRecorderController?.toggleMeeting(details: note.object as? MeetingDetails)
            }
            .store(in: &cancellables)
        _ = HistoryService.shared
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--meeting-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.miniRecorderController?.runMeetingDemo()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--recorder-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.miniRecorderController?.runVisualDemo()
            }
        }
        #endif

        WritingPolishUserDefaults.registerDefaults(in: .standard)
        // Transcription defaults to on-device only (privacy-safe) until the user opts into cloud.
        TranscriptionModeUserDefaults.registerDefaults()
        DictationHints.migrateStoredLanguage()
        // Start network monitoring early so `auto` mode can pre-decide before the first dictation.
        _ = NetworkReachability.shared
        // Validate cleanup model IDs against the live OpenRouter list; log + repair stale slugs.
        Task(priority: .utility) { await ModelValidationService.validateOnStartup() }

        // Register defaults so hotkeyEnabled is true when first launched
        UserDefaults.standard.register(defaults: ["hotkeyEnabled": true])

        // Keep the macOS login-item registration in sync with the user's preference.
        LaunchAtLoginService.syncWithPreference()

        // Setup dynamic hotkey monitoring based on user selection
        setupHotkeyMonitoring()

        // The Fn event tap can only be created once Accessibility is granted. If it was missing
        // at launch, build the tap (and reinstall the key monitors) as soon as it is granted,
        // instead of requiring a relaunch.
        PermissionService.shared.$isAccessibilityGranted
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleAccessibilityGranted() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return }
            MainActor.assumeIsolated { self?.lastExternalApp = app }
        }

        // Seed permission state once (off-main), then keep it fresh whenever the app comes
        // forward. Cheaper than a permanent poll, and the values are read on the hotkey
        // hot path, so they must never be stale.
        Task { await PermissionService.shared.refresh() }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in await PermissionService.shared.refresh() }
        }

        HistoryService.shared.resumeQueuedDictations()

        UpdateService.shared.showUpdateWindowPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.showUpdateWindow()
            }
            .store(in: &cancellables)

        startScheduledUpdateChecks()

        // Reopened by an automatic update that ran with no window open: stay out of the way.
        if UserDefaults.standard.bool(forKey: "hasCompletedOnboarding"),
           UpdateService.shouldOpenWithoutWindow() {
            closeMainWindows()
            DispatchQueue.main.async { [weak self] in self?.closeMainWindows() }
        }

        // After the main window, so the news lands on top of it.
        if !AppStorageIsolation.isRunningTests, RenameNotice.shouldShow() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showRenameNotice() }
        }

        // Scan disk for Core ML models, sync `selectedModelVariant`, then warm WhisperKit so the first hotkey is responsive.
        Task(priority: .userInitiated) {
            await ModelDownloadService.shared.refreshDownloadedModels()
            await SelectedModelPreference.preloadSelectedModelIfDownloaded()
        }

    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        keyboardFocusVisibility.hide()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MeetingRecorder.shared.active else { return .terminateNow }
        NotificationCenter.default.publisher(for: .meetingFinished).first()
            .sink { _ in sender.reply(toApplicationShouldTerminate: true) }
            .store(in: &cancellables)
        MeetingRecorder.shared.stop(transcribe: false)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting closes every window after this. That is not the user closing the news.
        renameWindow = nil
        scheduledUpdateChecks?.cancel()
        keyboardFocusVisibility.stopMonitoring()
    }

    // MARK: - Background agent / Dock icon

    /// Apply the Dock-icon policy: run as a background agent (`.accessory`, no Dock icon,
    /// no ⌘-Tab entry) unless the user opted to show the Dock icon — or onboarding hasn't
    /// been completed yet, in which case a normal focusable window is required.
    func applyActivationPolicy() {
        let showDock = UserDefaults.standard.bool(forKey: "showDockIcon")
        let onboardingDone = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
        let policy: NSApplication.ActivationPolicy =
            (showDock || !onboardingDone) ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    /// Bring the app forward with a Dock presence so an opened window is focusable.
    /// Called right before the dashboard window is opened from the menu bar.
    func presentDashboardForeground() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === renameWindow { RenameNotice.markSeen() }
        // The rest is only relevant when running as a background agent.
        guard !UserDefaults.standard.bool(forKey: "showDockIcon") else { return }

        // After the window finishes closing, drop back to a background agent if no
        // standard app window remains visible.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.hasVisibleStandardWindow() else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// A "standard" window is any visible titled window (dashboard, onboarding, or the update
    /// sheet) — but not the borderless mini-recorder panel or the menu-bar popover. The update
    /// window is intentionally counted so the Dock icon stays present while it is on screen.
    private func hasVisibleStandardWindow(otherThan excluded: [NSWindow?] = []) -> Bool {
        for window in NSApp.windows where !excluded.contains(where: { $0 === window }) {
            guard window.isVisible else { continue }
            if window is NSPanel { continue }
            if window.styleMask.contains(.titled) {
                return true
            }
        }
        return false
    }

    private func closeMainWindows() {
        for window in NSApp.windows where window.isVisible && !(window is NSPanel)
            && window.styleMask.contains(.titled) {
            window.close()
        }
    }

    // MARK: - Public API (called from MenuBarDashboardView)

    func startRecordingFromMenuBar() {
        miniRecorderController?.startRecording()
    }

    /// Paste the most recent transcript into the app the user was working in.
    func pasteLastTranscriptFromMenuBar() {
        guard let item = HistoryService.shared.lastTranscript else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let isSelfFrontmost =
            frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        miniRecorderController?.pasteExistingTranscript(
            item, into: isSelfFrontmost ? lastExternalApp : frontmost)
    }

    // MARK: - Emoji Picker Suppression

    private func suppressEmojiPicker() {
        let dummyKeyCode: CGKeyCode = 0x50  // F19 (80)
        let eventSource = CGEventSource(stateID: .hidSystemState)

        if let keyDown = CGEvent(
            keyboardEventSource: eventSource, virtualKey: dummyKeyCode, keyDown: true)
        {
            keyDown.post(tap: .cghidEventTap)
        }

        if let keyUp = CGEvent(
            keyboardEventSource: eventSource, virtualKey: dummyKeyCode, keyDown: false)
        {
            keyUp.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Hotkey Monitoring

    private func setupHotkeyMonitoring() {
        setupSuppressingHotkeyEventTap()

        // flagsChanged: handles modifier-only keys (Fn/Globe, ⌘, ⌃, ⌥, ⇧, Caps Lock)
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) {
            [weak self] event in
            self?.handleFlagsChangedEvent(event)
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) {
            [weak self] event in
            self?.handleFlagsChangedEvent(event)
            return event
        }

        // keyDown: F-keys, custom combos, and recording cancellation
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            self?.handleKeyDownEvent(event)
        }
        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            self?.handleKeyDownEvent(event)
            return event
        }

        // keyUp: stop recording in hold-mode for F-keys and custom combos
        globalKeyUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyUp) {
            [weak self] event in
            self?.handleKeyUpEvent(event)
        }
        localKeyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) {
            [weak self] event in
            self?.handleKeyUpEvent(event)
            return event
        }
    }

    private func handleAccessibilityGranted() {
        guard hotkeyEventTap == nil else { return }
        removeHotkeyMonitors()
        setupHotkeyMonitoring()
    }

    private func removeHotkeyMonitors() {
        for monitor in [
            globalFlagsMonitor, localFlagsMonitor, globalKeyDownMonitor, localKeyDownMonitor,
            globalKeyUpMonitor, localKeyUpMonitor,
        ] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyDownMonitor = nil
        localKeyDownMonitor = nil
        globalKeyUpMonitor = nil
        localKeyUpMonitor = nil
    }

    private func setupSuppressingHotkeyEventTap() {
        guard hotkeyEventTap == nil else { return }

        let eventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else {
                return Unmanaged.passUnretained(event)
            }

            let appDelegate = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
            return appDelegate.handleHotkeyEventTap(type: type, event: event)
        }

        guard
            let eventTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(eventMask),
                callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else {
            print("Failed to create suppressing hotkey event tap")
            return
        }

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)

        hotkeyEventTap = eventTap
        hotkeyEventTapSource = runLoopSource
    }

    // MARK: - Event Tap (Fn/Globe and active dictation Escape)

    private func handleHotkeyEventTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let hotkeyEventTap {
                CGEvent.tapEnable(tap: hotkeyEventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53,
           miniRecorderController?.capturesEscape == true {
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.isHotkeyPressed = false
                    NotificationCenter.default.post(name: .recordingEscapeRequested, object: nil)
                }
            }
            return nil
        }

        guard type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }

        let currentHotkey = getSelectedHotkey()
        guard currentHotkey == .fn else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == currentHotkey.keyCode else {
            return Unmanaged.passUnretained(event)
        }

        let isPressed = event.flags.contains(.maskSecondaryFn)
        DispatchQueue.main.async { [weak self] in
            self?.handleHotkeyStateChange(isPressed: isPressed)
        }

        // Suppress the Fn flagsChanged event so terminal apps do not receive raw CSI sequences.
        return nil
    }

    // MARK: - flagsChanged handler (modifier-only keys)

    private func handleFlagsChangedEvent(_ event: NSEvent) {
        let currentHotkey = getSelectedHotkey()
        guard !currentHotkey.usesKeyDownEvents else { return }
        guard event.keyCode == currentHotkey.keyCode else { return }

        // Caps Lock reports the LOCK toggle state, not a physical press/release: each tap
        // flips the LED and only one flagsChanged arrives per tap (there is no separate
        // "key up"). Drive recording as a pure toggle — start when idle, stop when recording —
        // so it behaves sanely in either recording mode and never strands a session the way a
        // press/release state machine would (the release event simply never comes).
        if currentHotkey == .capsLock {
            handleCapsLockToggle()
            return
        }

        // The left/right-specific bit, so holding the other Option (or Shift, ⌘, ⌃) can't hide
        // a release and make the next press look like "already pressed".
        // Events without left/right detail (remappers, remote input) use the generic flag.
        let isPressed: Bool
        if let mask = currentHotkey.deviceModifierMask,
           event.modifierFlags.rawValue & HotkeyOption.allDeviceModifierBits != 0
            || !event.modifierFlags.contains(currentHotkey.modifierFlag) {
            isPressed = event.modifierFlags.rawValue & mask != 0
        } else {
            isPressed = event.modifierFlags.contains(currentHotkey.modifierFlag)
        }

        handleHotkeyStateChange(isPressed: isPressed)
    }

    /// Toggle recording for the Caps Lock hotkey. See `handleFlagsChangedEvent` for why Caps
    /// Lock cannot use the normal press/release path.
    private func handleCapsLockToggle() {
        guard UserDefaults.standard.bool(forKey: "hotkeyEnabled") else { return }
        // Both the global and local flags monitors fire for a single physical tap; the 50ms
        // dedup window collapses them into one toggle.
        guard !isDuplicateHotkeyEvent(isPressed: true) else { return }

        // "Starting" counts as recording, so a tap during mic warm-up stops instead of being lost.
        if AudioRecordingService.shared.isRecordingOrStarting {
            miniRecorderController?.stopRecording()
        } else {
            miniRecorderController?.startRecording()
        }
    }

    // MARK: - keyDown handler (F-keys, custom combos, cancellation)

    private func handleKeyDownEvent(_ event: NSEvent) {
        let currentHotkey = getSelectedHotkey()

        // For F-keys / custom combos: first keyDown (not repeat) triggers recording
        if currentHotkey.usesKeyDownEvents && !event.isARepeat {
            if isKeyDownMatchingHotkey(event: event, hotkey: currentHotkey) {
                handleHotkeyStateChange(isPressed: true)
                return
            }
        }

        // The recorder owns Escape so a normal hold-to-talk take can be recovered.
        guard event.keyCode != 53 else { return }

        // Another key while a modifier-only hotkey is held means the modifier is being used
        // to type (⌥2 for @ on a Swedish layout) or for a shortcut, not to dictate.
        guard isHotkeyPressed else { return }
        guard !event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return }
        guard !currentHotkey.usesKeyDownEvents else { return }
        guard event.keyCode != currentHotkey.keyCode else { return }
        // Only a take the microphone is on for. A press the recorder refused (the last
        // dictation still being written) must not cancel that transcription.
        guard AudioRecordingService.shared.isMicBusy else { return }

        // A brushed key a moment in is typing: drop the take quietly. Later, the take is real
        // speech, so stop and keep it in History (as Escape does) instead of deleting it.
        let recorder = AudioRecordingService.shared
        let isRealTake = recorder.isRecording
            && recorder.recordingStartTime.map { Date().timeIntervalSince($0) > 1.5 } == true

        if UserDefaults.standard.integer(forKey: "recordingMode") == 1 {
            // Toggle mode: only the take this press just started. A press that stopped a
            // recording already did its job.
            guard pressStartedRecording else { return }
            pressStartedRecording = false
        } else {
            isHotkeyPressed = false
        }
        if isRealTake {
            NotificationCenter.default.post(name: .recordingEscapeRequested, object: nil)
        } else {
            miniRecorderController?.cancelRecording()
        }
    }

    // MARK: - keyUp handler (hold-mode stop for F-keys / custom combos)

    private func handleKeyUpEvent(_ event: NSEvent) {
        let currentHotkey = getSelectedHotkey()
        guard currentHotkey.usesKeyDownEvents else { return }
        guard isKeyUpMatchingHotkey(event: event, hotkey: currentHotkey) else { return }
        handleHotkeyStateChange(isPressed: false)
    }

    // MARK: - Hotkey matching helpers

    private func isKeyDownMatchingHotkey(event: NSEvent, hotkey: HotkeyOption) -> Bool {
        switch hotkey {
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19:
            return event.keyCode == hotkey.keyCode

        case .custom:
            guard CustomShortcutStorage.isSet else { return false }
            let storedKeyCode = CustomShortcutStorage.keyCode
            let storedModifiers = CustomShortcutStorage.modifiers
            // Mask to the same canonical modifier set used when the shortcut was recorded
            // (excludes Caps Lock / Fn / numeric-pad / Help), so an incidental bit doesn't
            // make a valid combo silently fail to match.
            let eventModifiers = Int(
                event.modifierFlags.intersection(CustomShortcutStorage.relevantModifiers).rawValue
            )
            return Int(event.keyCode) == storedKeyCode && eventModifiers == storedModifiers

        default:
            return false
        }
    }

    /// keyUp matching deliberately ignores modifier state. When the user releases a custom
    /// combo, the modifier keys often lift a few milliseconds before the main key, so by the
    /// time the main key's keyUp arrives `modifierFlags` no longer matches what was stored.
    /// The keyCode alone uniquely identifies the hotkey being released, which is all the
    /// hold-mode stop path needs.
    private func isKeyUpMatchingHotkey(event: NSEvent, hotkey: HotkeyOption) -> Bool {
        switch hotkey {
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19:
            return event.keyCode == hotkey.keyCode

        case .custom:
            guard CustomShortcutStorage.isSet else { return false }
            return Int(event.keyCode) == CustomShortcutStorage.keyCode

        default:
            return false
        }
    }

    // MARK: - Recording state machine

    private func handleHotkeyStateChange(isPressed: Bool) {
        // Respect the enabled/disabled toggle
        guard UserDefaults.standard.bool(forKey: "hotkeyEnabled") else { return }
        guard !isDuplicateHotkeyEvent(isPressed: isPressed) else { return }

        let currentHotkey = getSelectedHotkey()
        if isPressed && !isHotkeyPressed {
            isHotkeyPressed = true

            if currentHotkey == .fn {
                suppressEmojiPicker()
            }

            let recordingMode = UserDefaults.standard.integer(forKey: "recordingMode")
            if recordingMode == 1 {
                // "Starting" counts as recording: a second press during warm-up stops.
                if AudioRecordingService.shared.isRecordingOrStarting {
                    pressStartedRecording = false
                    miniRecorderController?.stopRecording()
                } else {
                    pressStartedRecording = true
                    miniRecorderController?.startRecording()
                }
            } else {
                miniRecorderController?.startRecording()
            }
        } else if !isPressed && isHotkeyPressed {
            isHotkeyPressed = false
            pressStartedRecording = false

            let recordingMode = UserDefaults.standard.integer(forKey: "recordingMode")
            if recordingMode == 0 {
                miniRecorderController?.stopRecording()
            }
        }
    }

    private func isDuplicateHotkeyEvent(isPressed: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let isDuplicate =
            abs(now - lastHandledHotkeyTimestamp) < 0.05
            && lastHandledHotkeyPressedState == isPressed

        lastHandledHotkeyTimestamp = now
        lastHandledHotkeyPressedState = isPressed
        return isDuplicate
    }

    // MARK: - Hotkey selection

    private func getSelectedHotkey() -> HotkeyOption {
        // Migration: honour legacy useFnKey setting
        if UserDefaults.standard.object(forKey: "useFnKey") != nil {
            let useFnKey = UserDefaults.standard.bool(forKey: "useFnKey")
            if useFnKey {
                UserDefaults.standard.set(HotkeyOption.fn.rawValue, forKey: "selectedHotkey")
                UserDefaults.standard.removeObject(forKey: "useFnKey")
                return .fn
            }
        }

        if let rawValue = UserDefaults.standard.string(forKey: "selectedHotkey"),
           let option = HotkeyOption(rawValue: rawValue)
        {
            return option
        }

        return .fn
    }

    // MARK: - Update Checking

    /// Looks for updates once a day (retrying every hour when offline) and, when the user
    /// turned on automatic installs, puts them in place while Hum is not in use.
    private func startScheduledUpdateChecks() {
        scheduledUpdateChecks = Task(priority: .utility) { [weak self] in
            let updates = UpdateService.shared
            let appFolder = Bundle.main.bundleURL.deletingLastPathComponent()
            await Task.detached(priority: .utility) {
                UpdateService.removeOldDownloads()
                UpdateService.removeStagingLeftovers(in: appFolder)
            }.value
            var nextTry = Date.distantPast
            while !Task.isCancelled {
                if Date() >= nextTry,
                   updates.isAutoUpdateEnabled, updates.shouldCheckForUpdates(),
                   !AudioRecordingService.shared.isMicBusy,
                   HistoryService.shared.retryingItemIDs.isEmpty {
                    nextTry = Date().addingTimeInterval(3600)
                    await updates.checkForUpdates(silent: true)
                }
                await self?.installUpdateWhenUnused()
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(15))
            }
        }
    }

    /// No key, click or mouse move for this long means nobody is about to dictate.
    private static let unusedTime: TimeInterval = 180

    private func installUpdateWhenUnused() async {
        // Two quiet checks in a row, so a job that is just handing over to the next one counts.
        let quiet = !AppActivity.shared.isBusy
        defer { wasQuietAtLastCheck = quiet }
        guard quiet, wasQuietAtLastCheck else { return }
        await UpdateService.shared.runAutomaticInstall(mainWindowOpen: hasVisibleStandardWindow(otherThan: [updateWindow, renameWindow])) {
            !AppActivity.shared.isBusy && !NSApp.isActive && !AppActivity.hasUnfinishedInput
                && AppActivity.secondsSinceUserInput >= Self.unusedTime
        }
    }

    private func showUpdateWindow() {
        guard let update = UpdateService.shared.availableUpdate else { return }
        // Never take focus in the middle of a dictation; show it once the mic is free.
        if AudioRecordingService.shared.isMicBusy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.showUpdateWindow() }
            return
        }

        if let existing = updateWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = UpdateSheet.makeWindow(
            UpdateSheet(update: update)
                .modifier(KeyboardFocusEffect(visibility: keyboardFocusVisibility)))
        followTheme(window)
        window.center()
        updateWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Unlike an update this asks for nothing, so it never takes focus from another app.
    private func showRenameNotice() {
        if AppActivity.shared.isBusy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.showRenameNotice() }
            return
        }
        let window = UpdateSheet.makeWindow(
            RenameNotice(close: { [weak self] in self?.renameWindow?.close() })
                .modifier(KeyboardFocusEffect(visibility: keyboardFocusVisibility)),
            title: "New Name")
        followTheme(window)
        window.center()
        renameWindow = window
        // Nor from a text field in Hum, where the next Return would close it unread.
        let isTyping = NSApp.keyWindow?.firstResponder is NSTextView
        if NSApp.isActive, !isTyping { window.makeKeyAndOrderFront(nil) } else { window.orderFrontRegardless() }
    }

    /// Follow Light or Dark chosen in Settings, like the rest of Hum.
    private func followTheme(_ window: NSWindow) {
        let theme = UserDefaults.standard.string(forKey: "appTheme").flatMap(AppTheme.init(rawValue:)) ?? .system
        switch theme {
        case .light: window.appearance = NSAppearance(named: .aqua)
        case .dark: window.appearance = NSAppearance(named: .darkAqua)
        case .system: window.appearance = nil
        }
    }
}
