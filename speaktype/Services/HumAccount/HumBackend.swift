import Foundation
import Security

/// Where the Hum Pro backend lives, and where this build keeps its device token.
///
/// Isolation rule (owner): Debug and test builds talk to the **dev** deployment only and keep
/// their token under a separate Keychain service, so they can never touch a real account.
/// Both URLs are compile-time constants. The production ones are placeholders until the
/// prod deployment and domain exist; `.invalid` is a reserved top-level domain, so a
/// placeholder can never reach anyone.
nonisolated enum HumBackend {
    /// Convex HTTP actions site of the production deployment (`https://<prod>.convex.site`).
    static let productionAPIBase = URL(string: "https://prod-deployment.hum.invalid")!
    /// Convex HTTP actions site of the dev deployment (personal Convex account, EU).
    /// Debug and test builds only.
    static let developmentAPIBase = URL(string: "https://earnest-greyhound-204.eu-west-1.convex.site")!
    private static let retiredDevelopmentHost = "graceful-pony-469.eu-west-1.convex.site"

    /// The sign-in page on the Hum site (`/account/connect`).
    static let productionAccountSite = URL(string: "https://hum.invalid")!
    static let developmentAccountSite = URL(string: "http://localhost:8767")!

    /// Debug builds may point at another dev deployment without a rebuild
    /// (`defaults write com.ludvighedin.speaktype.dev humDevAPIBase https://…`), never at prod.
    static let devOverrideKey = "humDevAPIBase"

    /// True when this process must stay on the dev deployment.
    static var usesDevelopment: Bool {
        #if DEBUG
        return true
        #else
        return AppStorageIsolation.isRunningTests
        #endif
    }

    static var apiBase: URL {
        resolveAPIBase(development: usesDevelopment, override: UserDefaults.standard.string(forKey: devOverrideKey))
    }

    static var accountSite: URL { usesDevelopment ? developmentAccountSite : productionAccountSite }

    /// Hum Cloud and the account only show once this build has a real backend. A Release
    /// build with the placeholder URL hides them, so nobody can pick something that can't work.
    static var isAvailable: Bool { isConfigured(apiBase) }

    static func isConfigured(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        return !host.hasSuffix(".invalid")
    }

    /// Pure so a test can prove a dev build never resolves the production URL, override or not.
    static func resolveAPIBase(development: Bool, override: String?) -> URL {
        guard development else { return productionAPIBase }
        if let override, let url = URL(string: override), url.scheme == "https",
           let host = url.host?.lowercased(), host != productionAPIBase.host,
           host != retiredDevelopmentHost {
            return url
        }
        return developmentAPIBase
    }

    static func endpoint(_ path: String) -> URL {
        apiBase.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    /// The Keychain service for the device token. Release: `com.hum.account`.
    /// Debug: `com.hum.account.SpeakType-Development`. Tests: `com.hum.account.SpeakType-Tests`.
    static let productionKeychainService = "com.hum.account"
    static var keychainService: String { productionKeychainService + AppStorageIsolation.keychainSuffix }

    /// The URL scheme the sign-in page returns to (`speaktype://connected?...`).
    static let callbackScheme = "speaktype"
    static let callbackHost = "connected"
}

/// The device token and when it expires, kept only in the Keychain.
nonisolated struct HumDeviceCredential: Codable, Equatable {
    var token: String
    var expiresAt: Date?
    /// After `/v1/me` rotates the token, the old one is kept until a call with the new one
    /// succeeds (the server accepts the old one for 24 hours).
    var previousToken: String?

    init(token: String, expiresAt: Date?, previousToken: String? = nil) {
        self.token = token
        self.expiresAt = expiresAt
        self.previousToken = previousToken
    }
}

/// Keychain storage for the device token. A separate service per build (see `HumBackend`).
nonisolated struct HumDeviceTokenStore {
    let service: String
    private let account = "device_token"
    private static let keychainLock = NSLock()

    static var live: HumDeviceTokenStore { HumDeviceTokenStore(service: HumBackend.keychainService) }

    func read() -> HumDeviceCredential? {
        Self.keychainLock.withLock { readKeychain() }
    }

    private func readKeychain() -> HumDeviceCredential? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(HumDeviceCredential.self, from: data)
    }

    /// Updates in place, so a dictation reading the token mid-rotation never finds it missing.
    @discardableResult
    func save(_ credential: HumDeviceCredential) -> Bool {
        Self.keychainLock.withLock { saveKeychain(credential) }
    }

    private func saveKeychain(_ credential: HumDeviceCredential) -> Bool {
        guard let data = try? JSONEncoder().encode(credential) else { return false }
        let match: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        // Re-assert this-device-only protection on every update, so an item can't keep a
        // weaker setting it was created with.
        let changes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(match as CFDictionary, changes as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    /// Runs one authorized call. A 401 on a freshly rotated token retries with the previous
    /// one and goes back to it; a success with the new one drops the previous one.
    /// Blocking Keychain work: call from a detached task.
    func withToken<T>(_ call: (String) async throws -> T) async throws -> T {
        guard let credential = read() else { throw HumAPIError.noLocalToken }
        return try await withToken(credential, call)
    }

    /// Uses an already captured credential so a request cannot switch accounts between steps.
    func withToken<T>(_ credential: HumDeviceCredential, _ call: (String) async throws -> T) async throws -> T {
        do {
            let result = try await call(credential.token)
            confirmWorking(credential.token)
            return result
        } catch HumAPIError.invalidToken where credential.previousToken != nil {
            let previous = credential.previousToken!
            let result = try await call(previous)
            // The rotated token never took: keep using the one that works.
            Self.keychainLock.withLock {
                if readKeychain()?.token == credential.token {
                    _ = saveKeychain(HumDeviceCredential(token: previous, expiresAt: credential.expiresAt))
                }
            }
            return result
        }
    }

    /// A call with `token` worked: the previous token is no longer needed.
    func confirmWorking(_ token: String) {
        Self.keychainLock.withLock {
            guard var current = readKeychain(), current.token == token, current.previousToken != nil else { return }
            current.previousToken = nil
            _ = saveKeychain(current)
        }
    }

    /// Stores a token `/v1/me` just rotated to, keeping `used` as the fallback.
    @discardableResult
    func rotate(to rotated: HumDeviceCredential, from used: HumDeviceCredential) -> Bool {
        Self.keychainLock.withLock {
            guard let current = readKeychain(), current.token == used.token else { return false }
            var next = rotated
            if next.expiresAt == nil { next.expiresAt = current.expiresAt }
            next.previousToken = current.token
            return saveKeychain(next) || saveKeychain(next)  // one retry
        }
    }

    @discardableResult
    func delete() -> Bool {
        Self.keychainLock.withLock {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
            ]
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
    }
}
