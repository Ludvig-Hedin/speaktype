import Foundation
import Security

/// API keys and the Hum device token live only in this app's Keychain. The keyboard never sees them.
enum KeyStore {
    private static let service = "com.ludvighedin.hum.ios.apikeys"
    /// The app's own group (its application identifier), never the group shared with the keyboard.
    private static let accessGroup = "XDBG7P4V96.com.ludvighedin.hum.ios"

    static func account(_ provider: CloudProvider) -> String {
        switch provider {
        case .openRouter: return "openrouter_api_key"
        case .openAI: return "openai_api_key"
        case .groq: return "groq_api_key"
        }
    }

    static var openRouterKey: String? { key(for: .openRouter) }

    static func key(for provider: CloudProvider) -> String? {
        guard let data = read(account(provider)), let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// Providers with a saved key.
    static var keyedProviders: [CloudProvider] {
        #if DEBUG
        if let snapshotKeys { return snapshotKeys }
        #endif
        return CloudProvider.allCases.filter { key(for: $0) != nil }
    }

    #if DEBUG
    /// Screenshots pretend these keys exist and never read the real ones.
    static var snapshotKeys: [CloudProvider]? = ProcessInfo.processInfo.arguments.contains("-uiSnapshots") ? [] : nil
    #endif

    /// Saves a pasted key under the company it belongs to. Returns that company, or nil.
    @discardableResult
    static func save(_ key: String) -> CloudProvider? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let provider = CloudProvider.provider(forKey: trimmed),
              write(Data(trimmed.utf8), account(provider)) else { return nil }
        return provider
    }

    static func delete(_ provider: CloudProvider) { remove(account(provider)) }

    // MARK: - Hum account token

    static func readData(_ account: String) -> Data? { read(account) }
    @discardableResult static func writeData(_ data: Data, _ account: String) -> Bool { write(data, account) }
    static func removeData(_ account: String) { remove(account) }

    // MARK: - Keychain

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrAccessGroup: accessGroup]
    }

    private static func read(_ account: String) -> Data? {
        if SnapshotMode.active { return nil }
        var lookup = query(account)
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func write(_ data: Data, _ account: String) -> Bool {
        if SnapshotMode.active { return false }
        // Replace in place, so a failed save never loses what was there.
        let updated = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        var item = query(account)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func remove(_ account: String) {
        if SnapshotMode.active { return }
        SecItemDelete(query(account) as CFDictionary)
    }

    /// A Mac can place `hum-setup.json` ({"openRouterKey": "..."}) in the app's Documents
    /// folder while installing a development build. Move it into the Keychain and delete it.
    static func importSetupFile() {
        if SnapshotMode.active { return }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = documents.appendingPathComponent("hum-setup.json")
        guard let data = try? Data(contentsOf: file) else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for value in json.values { save(value) }
        }
    }

    /// The autocorrect word list made on the Mac from the user's own messages
    /// (Tools/build-lexicon.swift), copied into Documents. Added to the keyboard's words.
    static func importWordsFile() {
        if SnapshotMode.active { return }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = documents.appendingPathComponent("hum-words.txt")
        guard let data = try? Data(contentsOf: file) else { return }
        let words = AutoCorrect.decode(data)
        guard !words.personal.isEmpty else { return }
        // The file stays until the words are safely saved, so a failed save tries again. The
        // keyboard saves to its own list, so it can't overwrite this one.
        guard PersonalWords.merge(into: .imported, counts: words.personal, fixes: words.fixes) else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
