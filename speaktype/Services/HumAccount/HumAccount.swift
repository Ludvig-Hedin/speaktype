import AppKit
import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import IOKit

/// Opens the sign-in page and returns the `speaktype://connected?...` URL it ends at.
/// A protocol so tests never open a real sign-in window.
protocol HumWebAuthenticating {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

enum HumSignInError: Error, Equatable {
    case cancelled
    case failed
}

/// The optional Hum account: sign in, plan and usage, billing links, sign out.
/// Everything free today works without it. Network and Keychain work runs off the main actor.
@MainActor
final class HumAccount: ObservableObject {
    static let shared = HumAccount()

    enum Phase: Equatable { case signedOut, signingIn, signedIn }

    /// The line under the Sign in button after a sign-in that didn't finish.
    enum SignInProblem: Equatable { case cancelled, failed }

    @Published private(set) var phase: Phase = .signedOut
    @Published private(set) var profile: HumAccountProfile?
    @Published var signInProblem: SignInProblem?
    /// The last Hum Cloud dictation fell back to the Mac's model because Hum Cloud was unreachable.
    @Published private(set) var cloudUnreachable = false
    @Published private(set) var suspendedUntil: Date?
    @Published private(set) var isOpeningBilling = false

    // Dependencies (replaced in tests).
    var makeAPI: () -> HumAPI
    let tokenStore: HumDeviceTokenStore
    let defaults: UserDefaults
    var authenticator: HumWebAuthenticating
    var openURL: (URL) -> Void
    var now: () -> Date

    static let profileKey = "humAccountProfile"
    static let shownNoticesKey = "humAccountShownNotices"
    static let suspendedUntilKey = "humAccountSuspendedUntil"
    /// Sign-in saved a token but the first `/v1/me` failed: finish signing in on the next refresh.
    static let awaitingProfileKey = "humAccountAwaitingProfile"

    /// Bumped on every sign-in and sign-out; late replies from an older session are dropped.
    private(set) var session = 0

    private struct PendingSignIn {
        let state: String
        let verifier: String
    }
    private var pending: PendingSignIn?
    private var pollTimer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var started = false
    private var clearingSession = false
    /// One message for the dictation pill, shown once (see `consumeRecorderNotice`).
    private(set) var pendingRecorderNotice: String?

    init(
        makeAPI: @escaping () -> HumAPI = { .live },
        tokenStore: HumDeviceTokenStore = .live,
        defaults: UserDefaults = AppStorageIsolation.accountDefaults,
        authenticator: HumWebAuthenticating? = nil,
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        now: @escaping () -> Date = { .now }
    ) {
        self.makeAPI = makeAPI
        self.tokenStore = tokenStore
        self.defaults = defaults
        self.authenticator = authenticator ?? SystemWebAuthenticator()
        self.openURL = openURL
        self.now = now
        if let data = defaults.data(forKey: Self.profileKey),
           let cached = try? HumAccountProfile.cacheDecoder.decode(HumAccountProfile.self, from: data) {
            profile = cached
            phase = .signedIn
        }
        if let until = defaults.object(forKey: Self.suspendedUntilKey) as? Date, until > now() {
            suspendedUntil = until
        }
        publishAccess()
    }

    // MARK: - Derived

    var isSignedIn: Bool { phase == .signedIn && profile != nil }

    /// Sign-in got a token but no profile yet (the first `/v1/me` failed). Not signed in.
    var awaitingProfile: Bool { defaults.bool(forKey: Self.awaitingProfileKey) }

    /// Hum Cloud can take the next dictation.
    var canUseCloud: Bool { HumCloudAccess.isUsable(now: now()) }

    /// Picking Hum Cloud needs the upgrade sheet first (signed out, free, trial over, Pro ended).
    var needsUpgradeForCloud: Bool { !(profile?.hasCloudPlan ?? false) || !isSignedIn }

    private func publishAccess() {
        HumCloudAccess.state = HumCloudAccess.State(
            signedIn: isSignedIn,
            planAllowsCloud: profile?.canUseCloud ?? false,
            suspendedUntil: suspendedUntil,
            session: session
        )
    }

    // MARK: - Lifecycle

    /// Launch: refresh now, on wake and every 10 minutes.
    func start() {
        guard !started else { return }
        started = true
        refreshSoon(delay: 0)
        pollTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon(delay: 0) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon(delay: 3) }
        }
    }

    /// Coalesces refreshes (several Hum Cloud calls in a row cost one `/v1/me`).
    func refreshSoon(delay: TimeInterval = 2) {
        guard isSignedIn || awaitingProfile, refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await self?.refresh()
            self?.refreshTask = nil
        }
    }

    // MARK: - Sign in

    func signIn() async {
        guard phase != .signingIn, !clearingSession else { return }
        signInProblem = nil
        let verifier = Self.randomURLSafe(bytes: 32)
        let state = Self.randomURLSafe(bytes: 16)
        pending = PendingSignIn(state: state, verifier: verifier)
        let previousPhase = phase
        phase = .signingIn
        publishAccess()

        // The computer name can block on a name lookup; read it off the main thread.
        let device = await Task.detached(priority: .userInitiated) { Self.deviceName }.value
        let url = Self.connectURL(state: state, challenge: Self.challenge(for: verifier), deviceName: device)
        do {
            let callback = try await authenticator.authenticate(url: url, callbackScheme: HumBackend.callbackScheme)
            _ = await handleCallback(callback)
            // The window closed with a reply this sign-in didn't ask for (wrong state).
            if pending != nil {
                pending = nil
                finishSignIn(problem: .failed)
            }
        } catch {
            // The callback may already have arrived through the app's URL handler.
            if pending != nil {
                pending = nil
                phase = profile == nil ? .signedOut : previousPhase
                signInProblem = (error as? HumSignInError) == .failed ? .failed : .cancelled
                publishAccess()
                if awaitingProfile { refreshSoon(delay: 5) }
            }
        }
    }

    /// `speaktype://connected?code=…&state=…` or `?error=cancelled&state=…`.
    @discardableResult
    func handleCallback(_ url: URL) async -> Bool {
        guard url.scheme == HumBackend.callbackScheme, url.host == HumBackend.callbackHost else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard let pending, value("state") == pending.state else { return true }
        self.pending = nil
        if value("error") != nil {
            finishSignIn(problem: value("error") == "cancelled" ? .cancelled : .failed)
            return true
        }
        guard let code = value("code"), !code.isEmpty else {
            finishSignIn(problem: .failed)
            return true
        }
        let api = makeAPI()
        let store = tokenStore
        let verifier = pending.verifier
        do {
            let credential = try await Task.detached(priority: .userInitiated) {
                let credential = try await api.redeem(
                    code: code, verifier: verifier, deviceName: Self.deviceName, macHash: Self.macHash())
                guard store.save(credential) else { throw HumSignInError.failed }
                return credential
            }.value
            defaults.removeObject(forKey: Self.awaitingProfileKey)
            // A new device token: nothing from an earlier session may act from here on.
            session += 1
            if profile != nil {
                profile = nil
                defaults.removeObject(forKey: Self.profileKey)
                HumSync.shared.accountChanged()
            }
            publishAccess()
            let generation = session
            do {
                let me = try await Task.detached(priority: .userInitiated) { try await api.me(token: credential.token) }.value
                guard generation == session else { return true }
                await saveRotation(me, used: credential)
                guard generation == session else { return true }
                completeSignIn(me)
            } catch {
                guard generation == session else { return true }
                // The token is saved; finish on the next refresh (launch, wake, 10 minutes).
                defaults.set(true, forKey: Self.awaitingProfileKey)
                finishSignIn(problem: .failed)
            }
        } catch {
            finishSignIn(problem: .failed)
        }
        return true
    }

    private func completeSignIn(_ me: HumAPI.Me) {
        defaults.removeObject(forKey: Self.awaitingProfileKey)
        phase = .signedIn
        signInProblem = nil
        apply(me)
        HumSync.shared.accountChanged()
    }

    /// `/v1/me` may hand back a new token: keep the used one as a fallback until it works.
    private func saveRotation(_ me: HumAPI.Me, used: HumDeviceCredential) async {
        guard let rotated = me.rotatedToken else { return }
        let store = tokenStore
        await Task.detached(priority: .utility) {
            store.rotate(to: rotated, from: used)
        }.value
    }

    private func finishSignIn(problem: SignInProblem) {
        phase = profile == nil ? .signedOut : .signedIn
        signInProblem = problem
        publishAccess()
        if awaitingProfile { refreshSoon(delay: 5) }
    }

    // MARK: - Refresh

    private var refreshing: Task<Void, Never>?

    /// One `/v1/me` at a time, so two refreshes can never both rotate the token.
    func refresh() async {
        if let refreshing { await refreshing.value; return }
        let task = Task { await self.performRefresh() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func performRefresh() async {
        guard phase != .signingIn else { return }
        let finishing = awaitingProfile && !isSignedIn
        guard isSignedIn || finishing else { return }
        let generation = session
        let api = makeAPI()
        let store = tokenStore
        do {
            let (me, used) = try await Task.detached(priority: .utility) { () throws -> (HumAPI.Me, HumDeviceCredential) in
                // A Keychain hiccup is not a sign-out (noLocalToken): keep the account.
                var used: String?
                let me = try await store.withToken { token in
                    used = token
                    return try await api.me(token: token)
                }
                return (me, HumDeviceCredential(token: used ?? "", expiresAt: nil))
            }.value
            // Signed out or into another account meanwhile: this reply is for an old session.
            guard generation == session, phase != .signingIn else { return }
            await saveRotation(me, used: used)
            guard generation == session, phase != .signingIn else { return }
            if finishing { completeSignIn(me) } else { apply(me) }
        } catch HumAPIError.invalidToken {
            // The server refused the token this Mac holds right now: signed out for real.
            guard generation == session, phase != .signingIn else { return }
            if finishing {
                defaults.removeObject(forKey: Self.awaitingProfileKey)
                _ = await Task.detached(priority: .utility) { store.delete() }.value
            } else {
                await clearSession(notice: "Signed out of Hum. Using this Mac's model.")
            }
        } catch {
            // Offline, server trouble or an unreadable Keychain: keep the last known plan.
        }
    }

    private func apply(_ me: HumAPI.Me) {
        let previous = profile
        profile = me.profile
        if let data = try? HumAccountProfile.cacheEncoder.encode(me.profile) { defaults.set(data, forKey: Self.profileKey) }
        // A pause after a 402/403 lifts only when the account really changed (new period,
        // upgrade, new trial), not because `/v1/me` and the relay briefly disagree.
        let accountChanged = previous?.plan != me.profile.plan
            || previous?.usage.resetsAt != me.profile.usage.resetsAt
            || previous?.periodEnd != me.profile.periodEnd
            || previous?.trialEndsAt != me.profile.trialEndsAt
        if me.profile.canUseCloud, suspendedUntil != nil, accountChanged { setSuspended(nil) }
        if me.profile.quotaUsedUp, let resets = me.profile.usage.resetsAt { setSuspended(resets) }
        if let notice = me.profile.notice, notice != previous?.notice, usesHumCloud {
            queueNotice(for: notice, profile: me.profile)
        }
        publishAccess()
    }

    private func setSuspended(_ date: Date?) {
        suspendedUntil = date
        if let date { defaults.set(date, forKey: Self.suspendedUntilKey) } else { defaults.removeObject(forKey: Self.suspendedUntilKey) }
        publishAccess()
    }

    // MARK: - Hum Cloud results

    enum CloudResult {
        case success
        case refused(HumAPIError)
        case unreachable
    }

    /// Called after every Hum Cloud transcription or polish.
    func noteCloudResult(_ result: CloudResult) {
        switch result {
        case .success:
            cloudUnreachable = false
        case .unreachable:
            cloudUnreachable = true
            queueNotice(key: "unreachable-\(Int(now().timeIntervalSince1970 / 3600))",
                        text: "Couldn't reach Hum Cloud. Used this Mac's model.", oncePerKey: true)
        case .refused(let error):
            switch error {
            case .quotaReached:
                let resets = profile?.usage.resetsAt ?? profile?.periodEnd ?? now().addingTimeInterval(3600)
                setSuspended(resets)
                queueNotice(for: .quotaReached, profile: profile)
            case .trialOver:
                setSuspended(now().addingTimeInterval(3600))
                queueNotice(for: .trialOver, profile: profile)
            case .noEntitlement:
                setSuspended(now().addingTimeInterval(3600))
                queueNotice(for: .proEnded, profile: profile)
            case .trialPaused:
                // New trials are paused for everyone; the plan itself is unchanged.
                setSuspended(now().addingTimeInterval(3600))
                queueNotice(key: "trial-paused-\(Int(now().timeIntervalSince1970 / 86_400))",
                            text: Self.trialPausedText, oncePerKey: true)
            case .invalidToken:
                // Maybe the token was just rotated: `/v1/me` re-reads it and signs out only
                // if the server refuses the current one too.
                Task { await refresh() }
                return
            default:
                break
            }
        }
        refreshSoon()
    }

    /// `session` is `HumCloudAccess.state.session` from when the request started; a result
    /// from before a sign-out or account switch is dropped.
    nonisolated static func reportCloudResult(_ result: CloudResult, session: Int) {
        Task { @MainActor in
            guard session == HumAccount.shared.session else { return }
            HumAccount.shared.noteCloudResult(result)
        }
    }

    /// "Try again" on the can't-reach row.
    func retryConnection() async {
        cloudUnreachable = false
        await refresh()
    }

    // MARK: - Recorder notice

    private var usesHumCloud: Bool {
        TranscriptionModeUserDefaults.selectedRemoteProvider == .humCloud
            || UserDefaults.standard.string(forKey: WritingPolishUserDefaults.cleanupProviderKey) == CleanupProvider.humCloud.rawValue
    }

    static let trialPausedText = "Hum Cloud trials are paused for now. Hum uses your Mac's model."

    static func recorderText(for notice: HumAccountProfile.Notice, profile: HumAccountProfile?) -> String {
        switch notice {
        case .quotaReached:
            if let date = profile?.usage.resetsAt ?? profile?.periodEnd {
                return "Hum Cloud hours used. Using this Mac until \(HumAccountFormat.dayMonth(date))."
            }
            return "Hum Cloud hours used. Using this Mac's model."
        case .trialOver: return "Hum Cloud trial over. Using this Mac's model."
        case .proEnded: return "Pro ended. Using this Mac's model."
        case .paymentFailed: return "Payment didn't go through. Pro keeps working for now."
        }
    }

    private func queueNotice(for notice: HumAccountProfile.Notice, profile: HumAccountProfile?) {
        let period = (profile?.usage.resetsAt ?? profile?.periodEnd).map { Int($0.timeIntervalSince1970) } ?? 0
        queueNotice(key: "\(notice.rawValue)-\(period)", text: Self.recorderText(for: notice, profile: profile), oncePerKey: true)
    }

    private func queueNotice(key: String, text: String, oncePerKey: Bool) {
        var shown = Set(defaults.stringArray(forKey: Self.shownNoticesKey) ?? [])
        if oncePerKey, shown.contains(key) { return }
        shown.insert(key)
        defaults.set(Array(shown.suffix(50)), forKey: Self.shownNoticesKey)
        pendingRecorderNotice = text
    }

    /// The pill shows this once, after the dictation it concerns.
    func consumeRecorderNotice() -> String? {
        defer { pendingRecorderNotice = nil }
        return pendingRecorderNotice
    }

    // MARK: - Billing

    func openCheckout(interval: HumAccountProfile.Interval) async {
        await openBilling { api, token in try await api.checkoutURL(token: token, interval: interval) }
    }

    func openPortal() async {
        let interval = profile?.interval ?? .year
        let generation = session
        await openBilling { api, token in
            do {
                return try await api.portalURL(token: token)
            } catch HumAPIError.noSubscription {
                // A trial may have nothing to manage. Use the same session for checkout.
                guard await self.ownsBillingSession(generation) else { throw CancellationError() }
                return try await api.checkoutURL(token: token, interval: interval)
            }
        }
    }

    private func openBilling(
        _ fetch: @escaping @Sendable (HumAPI, String) async throws -> URL
    ) async {
        guard isSignedIn, !isOpeningBilling else { return }
        isOpeningBilling = true
        defer { isOpeningBilling = false }
        let generation = session
        let api = makeAPI()
        let store = tokenStore
        do {
            guard let credential = await Task.detached(priority: .userInitiated, operation: { store.read() }).value else {
                throw HumAPIError.noLocalToken
            }
            guard ownsBillingSession(generation) else { return }
            let url = try await Task.detached(priority: .userInitiated) {
                try await store.withToken(credential) { token in
                    guard await self.ownsBillingSession(generation) else { throw CancellationError() }
                    return try await fetch(api, token)
                }
            }.value
            guard ownsBillingSession(generation) else { return }
            openURL(url)
        } catch HumAPIError.invalidToken {
            guard ownsBillingSession(generation) else { return }
            await clearSession(notice: nil)
        } catch {
            if ownsBillingSession(generation) { cloudUnreachable = true }
        }
    }

    private func ownsBillingSession(_ generation: Int) -> Bool { session == generation && isSignedIn }

    // MARK: - Sign out

    func signOut() async {
        guard !clearingSession else { return }
        let api = makeAPI()
        let store = tokenStore
        let generation = session
        let credential = await Task.detached(priority: .userInitiated) { store.read() }.value
        guard generation == session, !clearingSession else { return }
        await clearSession(notice: usesHumCloud ? "Signed out of Hum. Using this Mac's model." : nil)
        if let credential {
            await Task.detached(priority: .userInitiated) {
                _ = try? await store.withToken(credential) { try await api.signOut(token: $0) }
            }.value
        }
    }

    private func clearSession(notice: String?) async {
        clearingSession = true
        defer { clearingSession = false }
        session += 1
        profile = nil
        defaults.removeObject(forKey: Self.awaitingProfileKey)
        publishAccess()
        let store = tokenStore
        _ = await Task.detached(priority: .userInitiated) { store.delete() }.value
        phase = .signedOut
        cloudUnreachable = false
        defaults.removeObject(forKey: Self.profileKey)
        setSuspended(nil)
        if let notice { pendingRecorderNotice = notice }
        publishAccess()
        HumSync.shared.accountChanged()
    }

    // MARK: - PKCE and device identity

    nonisolated static func connectURL(state: String, challenge: String, deviceName: String) -> URL {
        var components = URLComponents(
            url: HumBackend.accountSite.appendingPathComponent("account/connect"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "challenge", value: challenge),
            URLQueryItem(name: "device", value: deviceName),
        ]
        return components.url!
    }

    nonisolated static func randomURLSafe(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return base64URL(Data(bytes))
    }

    /// S256: base64url(SHA-256(verifier)).
    nonisolated static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static var deviceName: String { Host.current().localizedName ?? "Mac" }

    /// A one-way hash of this Mac's hardware id, so the backend can limit trials per Mac
    /// without learning the id itself.
    nonisolated static func macHash() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = (IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String) ?? "unknown"
        let digest = SHA256.hash(data: Data(("hum-trial:" + uuid).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Previews (DEBUG snapshots)

    #if DEBUG
    static func preview(
        profile: HumAccountProfile?, problem: SignInProblem? = nil, unreachable: Bool = false
    ) -> HumAccount {
        let suite = UserDefaults(suiteName: "com.ludvighedin.speaktype.preview.\(UUID().uuidString)")!
        let account = HumAccount(
            tokenStore: HumDeviceTokenStore(service: "com.hum.account.preview"), defaults: suite,
            authenticator: SystemWebAuthenticator(), openURL: { _ in })
        account.profile = profile
        account.phase = profile == nil ? .signedOut : .signedIn
        account.signInProblem = problem
        account.cloudUnreachable = unreachable
        HumCloudAccess.state = .init()
        return account
    }
    #endif
}

// MARK: - System sign-in window

/// `ASWebAuthenticationSession`: a small system browser sheet that shares the user's
/// browser sign-ins and hands back the `speaktype://` callback.
final class SystemWebAuthenticator: NSObject, HumWebAuthenticating, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: HumSignInError.cancelled)
                } else {
                    continuation.resume(throwing: HumSignInError.failed)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() { continuation.resume(throwing: HumSignInError.failed) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) ?? ASPresentationAnchor()
    }
}

// MARK: - Formatting

enum HumAccountFormat {
    /// "3 January".
    static func dayMonth(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.setLocalizedDateFormatFromTemplate("d MMMM")
        return f.string(from: date)
    }

    /// "6 h 12 min", "48 min", "15 h".
    static func duration(seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded(.down))
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if rest == 0 { return "\(hours) h" }
        return "\(hours) h \(rest) min"
    }

    static func daysLeft(until date: Date, now: Date) -> Int {
        max(0, Int(ceil(date.timeIntervalSince(now) / 86_400)))
    }
}
