import AppKit
import KeyboardShortcuts
import SwiftData
import SwiftUI

@main
struct speaktypeApp: App {
    @AppStorage("hasCompletedOnboarding") var hasCompletedOnboarding: Bool = false
    @AppStorage("appTheme") private var appTheme: AppTheme = .system
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon: Bool = true
    @AppStorage("hotkeyEnabled") private var hotkeyEnabled: Bool = true

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    // License Manager
    @StateObject private var licenseManager = LicenseManager.shared

    // Trial Manager
    @StateObject private var trialManager = TrialManager.shared

    init() {
        AppFonts.register()
        // For UI testing: bypass onboarding automatically
        if ProcessInfo.processInfo.arguments.contains("--uitesting") {
            hasCompletedOnboarding = true
        }
    }

    var body: some Scene {
        // Main Dashboard Window (Hidden by default, opened via Menu Bar or Dock)
        WindowGroup("Hum", id: "main-dashboard") {
            if #available(macOS 15, *) {
                dashboardContent.windowFullScreenBehavior(.enabled)
            } else {
                dashboardContent
            }
        }
        .defaultSize(width: 1200, height: 800)
        // No separate title bar: the sidebar runs to the top edge and the traffic lights sit
        // on it, so the frame and the app are one colour (owner, 2026-12-07).
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: ["main-dashboard", "open"])
        .commands {
            SidebarCommands()
        }

        // Menu Bar Extra (Always running listener)
        MenuBarExtra(isInserted: $showMenuBarIcon) {
            ThemeProvider {
                MenuBarDashboardView(
                    openDashboard: openDashboard,
                    startRecording: startRecordingFromMenuBar,
                    pasteLastTranscript: { appDelegate.pasteLastTranscriptFromMenuBar() },
                    quit: { NSApplication.shared.terminate(nil) }
                )
            }
            .preferredColorScheme(appTheme.colorScheme)
            .tint(Color.controlTint)
            .modifier(KeyboardFocusEffect(visibility: appDelegate.keyboardFocusVisibility))
        } label: {
            // Icon changes when the hotkey is disabled so the user has a persistent visual cue
            Label(
                "Hum",
                systemImage: hotkeyEnabled ? "waveform" : "waveform.badge.minus"
            )
            .labelStyle(.iconOnly)
        }
        .menuBarExtraStyle(.window)
    }

    private var dashboardContent: some View {
        ThemeProvider {
            Group {
                if hasCompletedOnboarding {
                    MainView()
                } else {
                    OnboardingView()
                }
            }
        }
        .environmentObject(licenseManager)
        .environmentObject(trialManager)
        .preferredColorScheme(appTheme.colorScheme)
        // Tint native controls in the app's control blue, never the user's system accent.
        .tint(Color.controlTint)
        .modifier(KeyboardFocusEffect(visibility: appDelegate.keyboardFocusVisibility))
    }

    // MARK: - Actions

    private func openDashboard() {
        // Ensure a Dock presence + focus so the window opens in front, even when the app
        // is running as a background agent (Dock icon hidden).
        appDelegate.presentDashboardForeground()
        if let url = URL(string: "speaktype://open") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startRecordingFromMenuBar() {
        appDelegate.startRecordingFromMenuBar()
    }
}
