import SwiftUI

@main
struct HumApp: App {
    @StateObject private var engine = DictationEngine.shared
    @StateObject private var setup = SetupState()
    @StateObject private var router = AppRouter()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        HumFonts.register()
        // Navigation titles in Inter, like every other heading in Hum.
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.largeTitleTextAttributes = [.font: HumFonts.uiFont("Inter Variable", 32, 550),
                                               .foregroundColor: UIColor(Hum.ink)]
        appearance.titleTextAttributes = [.font: HumFonts.uiFont("Inter Variable", 17, 550),
                                          .foregroundColor: UIColor(Hum.ink)]
        let scrolled = UINavigationBarAppearance()
        scrolled.configureWithDefaultBackground()
        scrolled.largeTitleTextAttributes = appearance.largeTitleTextAttributes
        scrolled.titleTextAttributes = appearance.titleTextAttributes
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().standardAppearance = scrolled
        UINavigationBar.appearance().compactAppearance = scrolled
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(engine)
                .environmentObject(setup)
                .environmentObject(router)
                .environmentObject(Library.shared)
                .environmentObject(AppSettings.shared)
                .environmentObject(MeetingRecorder.shared)
                .environmentObject(MeetingProcessor.shared)
                .environmentObject(HumAccount.shared)
                .environmentObject(HumSync.shared)
                .environmentObject(LocalWhisper.shared)
                .onOpenURL { url in open(url) }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    setup.refresh()
                    #if DEBUG
                    if SnapshotDirector.isActive { return }
                    #endif
                    MeetingProcessor.shared.resumeAll()
                    Task {
                        await HumAccount.shared.refresh()
                        await HumSync.shared.syncNow()
                    }
                }
                .onAppear {
                    setup.refresh()
                    #if DEBUG
                    if SnapshotDirector.isActive {
                        SnapshotDirector.shared.run(router: router)
                        return
                    }
                    #endif
                    HumSync.shared.start()
                    MeetingProcessor.shared.resumeAll()
                }
        }
    }

    private func open(_ url: URL) {
        if url.isFileURL {
            router.tab = .files
            Task {
                if let id = await MeetingProcessor.shared.importFile(url) { router.filesPath = [id] }
                // iOS hands shared files over as a copy in Documents/Inbox; Hum has its own now.
                if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
            }
            return
        }
        engine.handle(url)
    }
}

/// Which tab is open and what is pushed in each, so links and screenshots can steer it.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable { case home, meetings, files, settings }

    @Published var tab: Tab = .home
    @Published var homePath: [HomeRoute] = []
    @Published var meetingsPath: [UUID] = []
    @Published var filesPath: [UUID] = []
    @Published var settingsPath: [SettingsRoute] = []
}

enum HomeRoute: Hashable { case history, dictation(UUID) }
enum SettingsRoute: Hashable { case language, dictionary, keyboard }

struct RootView: View {
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "waveform", value: AppRouter.Tab.home) {
                NavigationStack(path: $router.homePath) {
                    HomeView()
                        .navigationDestination(for: HomeRoute.self) { route in
                            switch route {
                            case .history: HistoryView()
                            case .dictation(let id): DictationDetailView(id: id).id(id)
                            }
                        }
                }
                .tint(Hum.ink)
            }
            Tab("Meetings", systemImage: "person.2", value: AppRouter.Tab.meetings) {
                NavigationStack(path: $router.meetingsPath) {
                    MeetingsView()
                        .navigationDestination(for: UUID.self) { MeetingDetailView(id: $0).id($0) }
                }
                .tint(Hum.ink)
            }
            Tab("Files", systemImage: "doc.text", value: AppRouter.Tab.files) {
                NavigationStack(path: $router.filesPath) {
                    FilesView()
                        .navigationDestination(for: UUID.self) { MeetingDetailView(id: $0).id($0) }
                }
                .tint(Hum.ink)
            }
            Tab("Settings", systemImage: "gearshape", value: AppRouter.Tab.settings) {
                NavigationStack(path: $router.settingsPath) {
                    SettingsView()
                        .navigationDestination(for: SettingsRoute.self) { route in
                            switch route {
                            case .language: LanguageView()
                            case .dictionary: DictionaryView()
                            case .keyboard: KeyboardSetupView()
                            }
                        }
                }
                .tint(Hum.ink)
            }
        }
        // Apple's glass tab bar marks the open tab in Hum's one blue; pages keep ink.
        .tint(Hum.blue)
    }
}

/// The things Hum needs, checked each time the app comes forward.
@MainActor
final class SetupState: ObservableObject {
    @Published private(set) var keyboardAdded = false
    @Published private(set) var fullAccess = false
    @Published private(set) var hasSpeech = false

    static let keyboardBundleID = "com.ludvighedin.hum.ios.keyboard"

    init() {
        #if DEBUG
        SetupStateBox.current = self
        #endif
    }

    func refresh() {
        #if DEBUG
        // Screenshot runs never touch the real Keychain or the setup file.
        if !SnapshotDirector.isActive {
            KeyStore.importSetupFile()
            KeyStore.importWordsFile()
        }
        #else
        KeyStore.importSetupFile()
        KeyStore.importWordsFile()
        #endif
        hasSpeech = TranscriptionRouter.shared.activeRoute != nil
        let keyboards = UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String] ?? []
        keyboardAdded = keyboards.contains(Self.keyboardBundleID)
        // Only a keyboard with Full Access can write to the shared Keychain group.
        fullAccess = Bridge.read(KeyboardReport.self, from: Bridge.keyboardName)?.fullAccess == true
        if fullAccess { keyboardAdded = true }
        #if DEBUG
        if SnapshotDirector.isActive { SnapshotDirector.shared.applySetup(self) }
        #endif
    }

    var keyboardReady: Bool { keyboardAdded && fullAccess }
    var isComplete: Bool { keyboardReady && hasSpeech }

    #if DEBUG
    func setPreview(keyboard: Bool, fullAccess: Bool, speech: Bool) {
        keyboardAdded = keyboard
        self.fullAccess = fullAccess
        hasSpeech = speech
    }
    #endif
}
