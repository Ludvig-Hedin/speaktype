import Foundation

/// The app's choices, saved the moment they change. Keys that the Mac also has use the
/// Mac's own names, so sync and support speak the same language.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum Key {
        static let route = "speechRoute"
        static let provider = "cloudProvider"
        static let localModel = "localWhisperModel"
        static let language = "transcriptionLanguage"
        static let dictionary = "dictationDictionary"
        static let polish = "writingPolishEnabled"
        static let removeFillers = "writingPolishRemoveFillers"
        static let summarizeMeetings = "summarizeMeetings"
    }

    let defaults: UserDefaults

    @Published var route: SpeechRoute { didSet { defaults.set(route.rawValue, forKey: Key.route) } }
    @Published var provider: CloudProvider { didSet { defaults.set(provider.rawValue, forKey: Key.provider) } }
    @Published var localModel: String { didSet { defaults.set(localModel, forKey: Key.localModel) } }
    /// "sv,en" as on the Mac; empty means Hum detects the language.
    @Published var language: String { didSet { defaults.set(language, forKey: Key.language); changed() } }
    /// One word per line.
    @Published var dictionary: String { didSet { defaults.set(dictionary, forKey: Key.dictionary); changed() } }
    @Published var polish: Bool { didSet { defaults.set(polish, forKey: Key.polish); changed() } }
    @Published var removeFillers: Bool { didSet { defaults.set(removeFillers, forKey: Key.removeFillers); changed() } }
    @Published var summarizeMeetings: Bool { didSet { defaults.set(summarizeMeetings, forKey: Key.summarizeMeetings) } }

    /// Called after a synced setting changes here, so sync can send it.
    var onSyncedChange: (() -> Void)?
    private var applyingRemote = false

    init(defaults: UserDefaults = AppSettings.store) {
        self.defaults = defaults
        route = SpeechRoute(rawValue: defaults.string(forKey: Key.route) ?? "") ?? .ownKey
        provider = CloudProvider(rawValue: defaults.string(forKey: Key.provider) ?? "") ?? .openRouter
        localModel = defaults.string(forKey: Key.localModel) ?? LocalModels.recommended.id
        language = defaults.string(forKey: Key.language) ?? "sv,en"
        dictionary = defaults.string(forKey: Key.dictionary) ?? ""
        polish = defaults.object(forKey: Key.polish) as? Bool ?? false
        removeFillers = defaults.object(forKey: Key.removeFillers) as? Bool ?? true
        summarizeMeetings = defaults.object(forKey: Key.summarizeMeetings) as? Bool ?? true
    }

    /// Screenshot runs keep their own preferences.
    nonisolated static var store: UserDefaults {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiSnapshots") {
            guard let isolated = UserDefaults(suiteName: "HumSnapshots") else { preconditionFailure("Missing snapshot defaults") }
            return isolated
        }
        #endif
        return .standard
    }

    var languages: [String] { DictationHints.languages(language) }
    var keywords: [String] { DictationHints.keywords(in: dictionary) }

    private func changed() {
        guard !applyingRemote else { return }
        onSyncedChange?()
    }

    /// Applies values that came from the account without sending them straight back.
    func applyRemote(_ change: (AppSettings) -> Void) {
        applyingRemote = true
        change(self)
        applyingRemote = false
    }
}

/// The spoken languages Hum offers, the Mac's list in its order.
enum Languages {
    static let all: [(code: String, name: String)] = [
        ("sv", "Swedish"), ("en", "English"), ("no", "Norwegian"), ("da", "Danish"), ("fi", "Finnish"),
        ("de", "German"), ("fr", "French"), ("es", "Spanish"), ("it", "Italian"), ("nl", "Dutch"),
        ("pl", "Polish"), ("pt", "Portuguese"),
    ]

    static func name(_ code: String) -> String { all.first { $0.code == code }?.name ?? code }

    /// "Swedish and English", "Detect automatically".
    static func summary(_ stored: String) -> String {
        let codes = DictationHints.languages(stored)
        guard !codes.isEmpty else { return "Detect automatically" }
        let names = codes.map(name)
        if names.count == 1 { return names[0] }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
