import SwiftUI

@main
struct HumApp: App {
    @StateObject private var engine = DictationEngine.shared
    @StateObject private var setup = SetupState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(engine)
                .environmentObject(setup)
                .onOpenURL { engine.handle($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { setup.refresh() }
                }
                .onAppear { setup.refresh() }
        }
    }
}

/// The four things Hum needs, checked each time the app comes forward.
@MainActor
final class SetupState: ObservableObject {
    @Published private(set) var keyboardAdded = false
    @Published private(set) var fullAccess = false
    @Published private(set) var hasKey = false

    static let keyboardBundleID = "com.ludvighedin.hum.ios.keyboard"

    func refresh() {
        KeyStore.importSetupFile()
        hasKey = KeyStore.openRouterKey != nil
        let keyboards = UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String] ?? []
        keyboardAdded = keyboards.contains(Self.keyboardBundleID)
        // Only a keyboard with Full Access can write to the shared Keychain group.
        fullAccess = Bridge.read(KeyboardReport.self, from: Bridge.keyboardName)?.fullAccess == true
        if fullAccess { keyboardAdded = true }
    }

    func savePastedKey(_ text: String?) -> Bool {
        guard let text, KeyStore.save(text) else { return false }
        hasKey = true
        return true
    }

    func removeKey() {
        KeyStore.delete()
        hasKey = false
    }

    var isComplete: Bool { keyboardAdded && fullAccess && hasKey }
}
