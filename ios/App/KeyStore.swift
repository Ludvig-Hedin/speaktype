import Foundation
import Security

/// The OpenRouter key lives only in this app's Keychain. The keyboard never sees it.
enum KeyStore {
    private static let service = "com.ludvighedin.hum.ios.apikeys"
    private static let account = "openrouter_api_key"
    /// The app's own group (its application identifier), never the group shared with the keyboard.
    private static let accessGroup = "XDBG7P4V96.com.ludvighedin.hum.ios"

    static var openRouterKey: String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrAccessGroup: accessGroup,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeKey(trimmed), let data = trimmed.data(using: .utf8) else { return false }
        let match: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrAccessGroup: accessGroup,
        ]
        // Replace in place, so a failed save never loses the key you already had.
        let updated = SecItemUpdate(match as CFDictionary, [kSecValueData: data] as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        var item = match
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrAccessGroup: accessGroup]
        SecItemDelete(query as CFDictionary)
    }

    static func looksLikeKey(_ text: String) -> Bool {
        text.hasPrefix("sk-or-") && text.count > 20 && !text.contains(where: \.isWhitespace)
    }

    /// A Mac can place `hum-setup.json` ({"openRouterKey": "..."}) in the app's Documents
    /// folder while installing a development build. Move it into the Keychain and delete it.
    static func importSetupFile() {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = documents.appendingPathComponent("hum-setup.json")
        guard let data = try? Data(contentsOf: file) else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let key = json["openRouterKey"] {
            save(key)
        }
    }
}
