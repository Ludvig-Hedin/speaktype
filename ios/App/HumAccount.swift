import Foundation
import UIKit

/// Where the Hum backend lives. The iPhone build talks to the development deployment until
/// the production one exists, so it never touches a real account by accident.
enum HumBackend {
    static let apiBase = URL(string: "https://earnest-greyhound-204.eu-west-1.convex.site")!
    /// The sign-in page (`/account/connect`), served from the Mac while in
    /// development (private Tailscale address). `defaults` key `humAccountSite` overrides it.
    static let defaultAccountSite = URL(string: "https://macbook-pro-2.taileab5f0.ts.net:8768")!
    static let callbackScheme = "hum"

    static var accountSite: URL {
        if let raw = UserDefaults.standard.string(forKey: "humAccountSite"), let url = URL(string: raw),
           url.scheme == "https" || url.scheme == "http" { return url }
        return defaultAccountSite
    }

    static func endpoint(_ path: String) -> URL {
        apiBase.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }
}

/// What `/v1/me` says about the account.
struct HumMe: Codable, Equatable {
    struct Usage: Codable, Equatable {
        var usedSeconds: Double
        var limitSeconds: Double
        var resetsAt: Double?
    }

    var email: String
    var plan: String
    var usage: Usage?
    var notice: String?
    var syncEnabled: Bool?
    var trialEndsAt: Double?
    var rotatedToken: String?
    var rotatedExpiresAt: Double?

    var syncID: String { PKCE.challenge(for: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    var hasCloud: Bool { ["pro", "trial", "grace"].contains(plan) && notice != "quota_reached" }

    var planLabel: String {
        switch plan {
        case "pro": return "Hum Pro"
        case "trial": return "Pro trial"
        case "grace": return "Hum Pro"
        default: return "Free"
        }
    }
}

/// One Hum account on this iPhone: sign in through the web page, keep the device token in the
/// Keychain, read the plan. Accounts and sync are free; Hum Cloud needs Pro.
@MainActor
final class HumAccount: ObservableObject {
    static let shared = HumAccount()

    enum Phase: Equatable { case signedOut, signingIn, signedIn }

    @Published private(set) var phase: Phase = .signedOut
    @Published private(set) var me: HumMe?
    @Published var error: String?

    private struct Credential: Codable {
        var token: String
        var expiresAt: Double?
        var previousToken: String?
        var accountID: String?
    }

    private static let tokenAccount = "hum_device_token"
    private var pending: (state: String, verifier: String)?
    private(set) var sessionID = UUID()

    init() {
        if credential != nil { phase = .signedIn }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiSnapshots") { phase = .signedOut }
        #endif
    }

    private var credential: Credential? {
        guard let data = KeyStore.readData(Self.tokenAccount) else { return nil }
        return try? JSONDecoder().decode(Credential.self, from: data)
    }

    var token: String? { phase == .signedIn ? credential?.token : nil }
    var isSignedIn: Bool { phase == .signedIn }
    var hasCloudAccess: Bool { isSignedIn && me?.hasCloud == true }
    var accountID: String? {
        guard isSignedIn else { return nil }
        return me?.syncID ?? credential?.accountID
    }

    // MARK: - Sign in

    /// The page to open in the system sign-in sheet.
    func signInURL() -> URL {
        let verifier = PKCE.verifier()
        let state = PKCE.verifier()
        pending = (state, verifier)
        phase = .signingIn
        error = nil
        var components = URLComponents(url: HumBackend.accountSite.appendingPathComponent("account/connect"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "device", value: UIDevice.current.name),
            URLQueryItem(name: "scheme", value: HumBackend.callbackScheme),
        ]
        return components.url!
    }

    func signInCancelled() {
        guard phase == .signingIn else { return }
        pending = nil
        phase = credential == nil ? .signedOut : .signedIn
    }

    /// `hum://connected?code=…&state=…`
    func finishSignIn(_ url: URL) async {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let pending, value("state") == pending.state else { return }
        guard let code = value("code") else {
            if value("error") != "cancelled" { error = "Sign-in didn't finish. Try again." }
            signInCancelled()
            return
        }
        do {
            var request = URLRequest(url: HumBackend.endpoint("/v1/devices/redeem"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "code": code, "verifier": pending.verifier, "deviceName": UIDevice.current.name,
                "macHash": Self.installHash, "platform": "ios",
            ])
            let (data, status) = try await TranscriptionRouter.shared.perform(request)
            guard self.pending?.state == pending.state else { return }
            guard (200...299).contains(status),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = json["token"] as? String else {
                error = "Sign-in didn't finish. Try again."
                signInCancelled()
                return
            }
            endSession()
            guard save(Credential(token: token, expiresAt: json["expiresAt"] as? Double)) else {
                error = "Sign-in didn't finish. Try again."
                return
            }
            phase = .signedIn
            await refresh()
        } catch {
            guard self.pending?.state == pending.state else { return }
            self.error = (error as? LocalizedError)?.errorDescription ?? "Sign-in didn't finish. Try again."
            signInCancelled()
        }
    }

    /// A random id for this install, hashed, so the account page can tell devices apart.
    private static var installHash: String {
        let key = "humInstallID"
        let id = UserDefaults.standard.string(forKey: key) ?? {
            let new = UUID().uuidString
            UserDefaults.standard.set(new, forKey: key)
            return new
        }()
        return PKCE.challenge(for: id)
    }

    // MARK: - Account

    func refresh() async {
        guard let token else { return }
        let session = sessionID
        do {
            let (data, status, _) = try await callWithHeaders("GET", "/v1/me", using: token)
            guard sessionID == session, self.token == token else { return }
            if status == 401 {
                endSession()
                error = "You were signed out. Sign in again."
                return
            }
            guard (200...299).contains(status), let me = try? JSONDecoder().decode(HumMe.self, from: data) else { return }
            let wasIdentified = accountID != nil
            if var credential, credential.accountID != me.syncID || me.rotatedToken != nil {
                credential.accountID = me.syncID
                if let rotated = me.rotatedToken {
                    credential.previousToken = credential.token
                    credential.token = rotated
                    credential.expiresAt = me.rotatedExpiresAt ?? credential.expiresAt
                }
                _ = save(credential)
            }
            self.me = me
            if !wasIdentified { HumSync.shared.schedule(after: 0) }
        } catch {}
    }

    func signOut() async {
        let token = token
        endSession()
        if let token { _ = try? await callWithHeaders("POST", "/v1/devices/signout", using: token) }
    }

    /// The one way a session ends (sign-out or an expired token): forget the token and
    /// everything that came from that account.
    private func endSession() {
        sessionID = UUID()
        pending = nil
        KeyStore.removeData(Self.tokenAccount)
        me = nil
        phase = .signedOut
        if AppSettings.shared.route == .humCloud { AppSettings.shared.route = .ownKey }
        HumSync.shared.resetAccount()
    }

    private func save(_ credential: Credential) -> Bool {
        guard let data = try? JSONEncoder().encode(credential) else { return false }
        return KeyStore.writeData(data, Self.tokenAccount)
    }

    /// An authorised call to the backend. Returns the body and status.
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
              headers: [String: String] = [:]) async throws -> (Data, Int) {
        let (data, status, _) = try await callWithHeaders(method, path, query: query, body: body, headers: headers)
        return (data, status)
    }

    /// The same call, with the response headers.
    func callWithHeaders(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
                         headers: [String: String] = [:]) async throws -> (Data, Int, [String: String]) {
        guard let token else { throw TranscriptionError.humCloud("Sign in to Hum first.") }
        return try await callWithHeaders(method, path, query: query, body: body, headers: headers, using: token)
    }

    private func callWithHeaders(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
                                 headers: [String: String] = [:], using token: String) async throws
        -> (Data, Int, [String: String]) {
        var components = URLComponents(url: HumBackend.endpoint(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await TranscriptionRouter.shared.performWithHeaders(request)
    }

    /// Hum Cloud's refusal in plain words.
    static func cloudRefusal(_ data: Data) -> String {
        let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        switch code {
        case "quota_reached": return "You've used this month's Hum Cloud time. Hum switches back when it resets."
        case "trial_over": return "Your Pro trial has ended. Use your own key or the model on this iPhone in Settings."
        case "no_entitlement": return "Hum Cloud needs Hum Pro. Use your own key or the model on this iPhone in Settings."
        case "trial_paused": return "Hum Cloud is paused for trials right now. Try again later."
        default: return "Hum Cloud couldn't write this down. Try again."
        }
    }

    #if DEBUG
    func setPreview(_ me: HumMe?) {
        self.me = me
        phase = me == nil ? .signedOut : .signedIn
    }
    #endif
}
