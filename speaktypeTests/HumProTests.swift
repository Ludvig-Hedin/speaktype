import AppKit
import AVFoundation
import KeyboardShortcuts
import XCTest
@testable import speaktype

// MARK: - Network stub

/// Answers every request from a handler; records what the app sent. No request leaves the Mac.
final class HumStubProtocol: URLProtocol {
    struct Recorded {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data
    }

    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, Data))?
    nonisolated(unsafe) static var holdResponse: ((URLRequest) -> HumHeldResponse?)?
    nonisolated(unsafe) static var recorded: [Recorded] = []
    /// Headers on every stubbed reply (for example `X-Hum-History-Revision`).
    nonisolated(unsafe) static var responseHeaders: [String: String] = [:]
    private static let lock = NSLock()

    static func reset() {
        lock.lock(); recorded = []; handler = nil; holdResponse = nil; responseHeaders = [:]; lock.unlock()
    }

    static var requests: [Recorded] { lock.lock(); defer { lock.unlock() }; return recorded }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        Self.lock.lock()
        Self.recorded.append(Recorded(
            method: request.httpMethod ?? "GET", url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:], body: body))
        let handler = Self.handler
        let holdResponse = Self.holdResponse
        let headers = Self.responseHeaders
        Self.lock.unlock()
        let (status, data) = handler?(request, body) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        let reply = {
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if let gate = holdResponse?(request) {
            gate.hold(reply)
        } else {
            reply()
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HumStubProtocol.self]
        return URLSession(configuration: config)
    }
}

final class HumHeldResponse {
    let started = XCTestExpectation(description: "The stub received the request")
    private let lock = NSLock()
    private var reply: (() -> Void)?
    private var released = false

    func hold(_ reply: @escaping () -> Void) {
        let alreadyReleased = lock.withLock {
            if !released { self.reply = reply }
            return released
        }
        started.fulfill()
        if alreadyReleased { reply() }
    }

    func release() {
        let reply = lock.withLock {
            released = true
            let reply = self.reply
            self.reply = nil
            return reply
        }
        reply?()
    }
}

private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private struct StubAuthenticator: HumWebAuthenticating {
    var result: (URL) throws -> URL
    func authenticate(url: URL, callbackScheme: String) async throws -> URL { try result(url) }
}

private let devBase = URL(string: "https://dev-deployment.hum.invalid")!

private func meJSON(
    plan: String = "pro", used: Double = 600, limit: Double = 54_000, notice: String? = nil,
    rotated: String? = nil, email: String = "anna@example.com"
) -> Data {
    var body: [String: Any] = [
        "email": email, "signInMethod": "apple", "plan": plan, "interval": "month",
        "periodEnd": 1_798_977_600_000, "trialEndsAt": NSNull(),
        "usage": ["usedSeconds": used, "limitSeconds": limit, "resetsAt": 1_798_977_600_000],
        "notice": notice ?? NSNull(), "syncEnabled": true,
    ]
    if let rotated { body["rotatedToken"] = rotated }
    return json(body)
}

// MARK: - Isolation (owner rule)

final class HumIsolationTests: XCTestCase {
    /// Test and Debug builds must never read the production Keychain service or call the
    /// production backend.
    func testTestBuildsNeverUseProductionKeychainOrURL() {
        XCTAssertTrue(HumBackend.usesDevelopment)
        XCTAssertNotEqual(HumBackend.apiBase.host, HumBackend.productionAPIBase.host)
        XCTAssertNotEqual(HumBackend.accountSite.host, HumBackend.productionAccountSite.host)
        XCTAssertNotEqual(HumBackend.keychainService, HumBackend.productionKeychainService)
        XCTAssertNotEqual(HumDeviceTokenStore.live.service, "com.hum.account")
        XCTAssertTrue(HumBackend.keychainService.hasPrefix("com.hum.account."))
        XCTAssertNotEqual(RemoteProvider.humCloud.transcriptionURL?.host, HumBackend.productionAPIBase.host)
        XCTAssertNotEqual(CleanupProvider.humCloud.chatCompletionsURL?.host, HumBackend.productionAPIBase.host)
        XCTAssertFalse(AppStorageIsolation.accountDefaults === UserDefaults.standard)
    }

    func testDevOverrideCanNeverPointAtProduction() {
        let prod = HumBackend.productionAPIBase.absoluteString
        XCTAssertEqual(HumBackend.resolveAPIBase(development: true, override: prod), HumBackend.developmentAPIBase)
        XCTAssertEqual(
            HumBackend.resolveAPIBase(development: true, override: "https://graceful-pony-469.eu-west-1.convex.site"),
            HumBackend.developmentAPIBase
        )
        XCTAssertEqual(HumBackend.resolveAPIBase(development: true, override: "http://insecure.example"), HumBackend.developmentAPIBase)
        XCTAssertEqual(
            HumBackend.resolveAPIBase(development: true, override: "https://other-dev.convex.site").host,
            "other-dev.convex.site")
        XCTAssertEqual(HumBackend.resolveAPIBase(development: false, override: "https://other-dev.convex.site"),
                       HumBackend.productionAPIBase)
    }

    /// A build whose backend is still a placeholder hides Hum Cloud and the account.
    func testPlaceholderBackendHidesHumCloud() {
        XCTAssertFalse(HumBackend.isConfigured(URL(string: "https://prod-deployment.hum.invalid")!))
        XCTAssertTrue(HumBackend.isConfigured(HumBackend.developmentAPIBase))
        XCTAssertTrue(HumBackend.isAvailable, "test builds use the real dev deployment")
    }

    func testHumCloudIgnoresEnvironmentKeys() {
        XCTAssertNil(RemoteProvider.humCloud.envVar)
        XCTAssertEqual(RemoteProvider.humCloud.keychainAccount, "")
    }
}

// MARK: - Account, sign-in, refresh, billing

@MainActor
final class HumAccountTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName = ""
    private var store: HumDeviceTokenStore!
    private var opened: [URL] = []

    override func setUp() async throws {
        HumStubProtocol.reset()
        suiteName = "com.ludvighedin.speaktype.tests.hum.\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)!
        store = HumDeviceTokenStore(service: "com.hum.account.SpeakType-Tests.\(UUID().uuidString)")
        opened = []
    }

    override func tearDown() async throws {
        store.delete()
        suite.removePersistentDomain(forName: suiteName)
        HumCloudAccess.state = .init()
        HumStubProtocol.reset()
    }

    private func makeAccount(_ auth: @escaping (URL) throws -> URL) -> HumAccount {
        let session = HumStubProtocol.session
        return HumAccount(
            makeAPI: { HumAPI(session: session, baseURL: devBase) },
            tokenStore: store, defaults: suite,
            authenticator: StubAuthenticator(result: auth),
            openURL: { [weak self] in self?.opened.append($0) })
    }

    /// The sign-in page echoes `state`; the stub plays it.
    private func callback(for url: URL, code: String? = "abc", error: String? = nil, state override: String? = nil) -> URL {
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
        var c = URLComponents(string: "speaktype://connected")!
        c.queryItems = [URLQueryItem(name: "state", value: override ?? state)]
        if let code { c.queryItems!.append(URLQueryItem(name: "code", value: code)) }
        if let error { c.queryItems!.append(URLQueryItem(name: "error", value: error)) }
        return c.url!
    }

    func testPKCEChallengeMatchesRFC7636() {
        XCTAssertEqual(
            HumAccount.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let url = HumAccount.connectURL(state: "s1", challenge: "c1", deviceName: "Anna's Mac")
        XCTAssertEqual(url.host, HumBackend.developmentAccountSite.host)
        XCTAssertEqual(url.path, "/account/connect")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "state" }?.value, "s1")
        XCTAssertEqual(items.first { $0.name == "challenge" }?.value, "c1")
        XCTAssertEqual(items.first { $0.name == "device" }?.value, "Anna's Mac")
        XCTAssertNotEqual(HumAccount.randomURLSafe(bytes: 32), HumAccount.randomURLSafe(bytes: 32))
    }

    func testSignInRedeemsCodeWithVerifierAndStoresToken() async throws {
        var sentChallenge = ""
        let account = makeAccount { url in
            sentChallenge = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                .first { $0.name == "challenge" }!.value!
            return self.callback(for: url)
        }
        HumStubProtocol.handler = { request, body in
            switch request.url!.path {
            case "/v1/devices/redeem": return (200, json(["token": "tok-1", "expiresAt": 1_900_000_000_000]))
            case "/v1/me": return (200, meJSON())
            default: return (404, Data())
            }
        }
        await account.signIn()

        XCTAssertEqual(account.phase, .signedIn)
        XCTAssertEqual(account.profile?.email, "anna@example.com")
        XCTAssertEqual(account.profile?.plan, .pro)
        XCTAssertNil(account.signInProblem)
        XCTAssertEqual(store.read()?.token, "tok-1")
        XCTAssertTrue(HumCloudAccess.isUsable())

        let redeem = try XCTUnwrap(HumStubProtocol.requests.first { $0.url.path == "/v1/devices/redeem" })
        XCTAssertNil(redeem.headers["Authorization"], "redeem never sends a token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: redeem.body) as? [String: String])
        XCTAssertEqual(body["code"], "abc")
        XCTAssertEqual(HumAccount.challenge(for: try XCTUnwrap(body["verifier"])), sentChallenge)
        XCTAssertEqual(body["macHash"]?.count, 64)
        let me = try XCTUnwrap(HumStubProtocol.requests.first { $0.url.path == "/v1/me" })
        XCTAssertEqual(me.headers["Authorization"], "Bearer tok-1")
        XCTAssertEqual(me.url.host, devBase.host)
    }

    func testCallbackWithWrongStateIsIgnored() async {
        let account = makeAccount { self.callback(for: $0, state: "forged") }
        HumStubProtocol.handler = { _, _ in (200, json(["token": "tok"])) }
        await account.signIn()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertEqual(account.signInProblem, .failed)
        XCTAssertTrue(HumStubProtocol.requests.isEmpty, "a forged callback must not redeem anything")
        // The same forged reply arriving through the app's URL handler is ignored too.
        let handled = await account.handleCallback(URL(string: "speaktype://connected?code=x&state=forged")!)
        XCTAssertTrue(handled)
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(store.read())
    }

    func testClosedSignInWindowShowsCancelledLine() async {
        let account = makeAccount { _ in throw HumSignInError.cancelled }
        await account.signIn()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertEqual(account.signInProblem, .cancelled)
    }

    func testPageReportedCancelAndExpiredCode() async {
        let cancelled = makeAccount { self.callback(for: $0, code: nil, error: "cancelled") }
        await cancelled.signIn()
        XCTAssertEqual(cancelled.signInProblem, .cancelled)

        let expired = makeAccount { self.callback(for: $0) }
        HumStubProtocol.handler = { _, _ in (400, json(["error": "invalid_code", "message": "Expired"])) }
        await expired.signIn()
        XCTAssertEqual(expired.phase, .signedOut)
        XCTAssertEqual(expired.signInProblem, .failed)
        XCTAssertNil(store.read())
    }

    func testRefreshSavesRotatedTokenAndKeepsExpiry() async throws {
        store.save(HumDeviceCredential(token: "old", expiresAt: Date(timeIntervalSince1970: 1_900_000_000)))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        XCTAssertTrue(account.isSignedIn, "cached plan restores the signed-in state at launch")
        HumStubProtocol.handler = { _, _ in (200, meJSON(plan: "trial", rotated: "new")) }
        await account.refresh()
        XCTAssertEqual(store.read()?.token, "new")
        XCTAssertEqual(store.read()?.expiresAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(account.profile?.plan, .trial)
        XCTAssertEqual(HumStubProtocol.requests.last?.headers["Authorization"], "Bearer old")
    }

    func testRevokedTokenSignsOut() async {
        store.save(HumDeviceCredential(token: "revoked", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (401, json(["error": "invalid_token", "message": "Signed out"])) }
        await account.refresh()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(account.profile)
        XCTAssertNil(store.read())
        XCTAssertNil(suite.data(forKey: HumAccount.profileKey))
        XCTAssertFalse(HumCloudAccess.isUsable())
    }

    /// Code review: an unreadable Keychain is not a sign-out.
    func testMissingLocalTokenKeepsTheAccount() async {
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        await account.refresh()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertTrue(HumStubProtocol.requests.isEmpty)
    }

    /// Code review: a relay 401 right after a token rotation must not sign out; `/v1/me`
    /// with the current token decides.
    func testRelay401ChecksTheCurrentTokenFirst() async throws {
        store.save(HumDeviceCredential(token: "rotated", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (200, meJSON()) }
        account.noteCloudResult(.refused(.invalidToken))
        await account.refresh()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(store.read()?.token, "rotated")
        XCTAssertEqual(HumStubProtocol.requests.first?.headers["Authorization"], "Bearer rotated")
    }

    /// Code review: `/v1/me` briefly disagreeing with the relay must not lift the pause.
    func testRefusalPauseStaysUntilThePlanChanges() async {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(plan: "trial", limit: 5_400), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        account.noteCloudResult(.refused(.trialOver))
        HumStubProtocol.handler = { _, _ in (200, meJSON(plan: "trial", limit: 5_400)) }
        await account.refresh()
        XCTAssertFalse(HumCloudAccess.isUsable(), "same plan: still paused")

        HumStubProtocol.handler = { _, _ in (200, meJSON(plan: "pro")) }
        await account.refresh()
        XCTAssertTrue(HumCloudAccess.isUsable(), "upgraded: Hum Cloud is back")
    }

    func testOfflineRefreshKeepsLastKnownPlan() async {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (503, Data()) }
        await account.refresh()
        XCTAssertEqual(account.profile?.plan, .pro)
        XCTAssertTrue(account.isSignedIn)
    }

    func testSignOutRevokesAndClears() async {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (204, Data()) }
        await account.signOut()
        XCTAssertEqual(HumStubProtocol.requests.first?.url.path, "/v1/devices/signout")
        XCTAssertEqual(HumStubProtocol.requests.first?.headers["Authorization"], "Bearer t")
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(store.read())
        XCTAssertFalse(HumCloudAccess.isUsable())
    }

    func testCheckoutAndPortalOpenServerURLsInBrowser() async throws {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(plan: "free", limit: 0), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/checkout"
                ? (200, json(["url": "https://sandbox.polar.sh/checkout/1"]))
                : (200, json(["url": "https://sandbox.polar.sh/portal/1"]))
        }
        await account.openCheckout(interval: .year)
        await account.openPortal()
        XCTAssertEqual(opened.map(\.absoluteString), ["https://sandbox.polar.sh/checkout/1", "https://sandbox.polar.sh/portal/1"])
        let checkout = try XCTUnwrap(HumStubProtocol.requests.first)
        XCTAssertEqual(checkout.method, "POST")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: checkout.body) as? [String: String], ["interval": "year"])
    }

    func testQuotaRefusalPausesHumCloudAndNotifiesOnce() {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        XCTAssertTrue(HumCloudAccess.isUsable())

        account.noteCloudResult(.refused(.quotaReached))
        XCTAssertFalse(HumCloudAccess.isUsable(), "the next dictation goes to the Mac's model")
        let notice = account.consumeRecorderNotice()
        XCTAssertEqual(notice?.hasPrefix("Hum Cloud hours used"), true)
        XCTAssertNil(account.consumeRecorderNotice(), "shown once")

        account.noteCloudResult(.refused(.quotaReached))
        XCTAssertNil(account.consumeRecorderNotice(), "same period: no second notice")
    }

    func testUnreachableFallbackShowsTheCantReachRow() {
        let account = makeAccount { $0 }
        account.noteCloudResult(.unreachable)
        XCTAssertTrue(account.cloudUnreachable)
        XCTAssertEqual(account.consumeRecorderNotice(), "Couldn't reach Hum Cloud. Used this Mac's model.")
        account.noteCloudResult(.success)
        XCTAssertFalse(account.cloudUnreachable)
    }

    func testProfileDecodingIsLenient() throws {
        let data = json([
            "email": "a@b.c", "plan": "grace", "periodEnd": "2027-01-10T12:00:00Z",
            "usage": ["usedSeconds": 10, "limitSeconds": 100], "notice": "something_new",
        ])
        let profile = try JSONDecoder().decode(HumAccountProfile.self, from: data)
        XCTAssertEqual(profile.plan, .grace)
        XCTAssertNil(profile.notice)
        XCTAssertEqual(profile.periodEnd, ISO8601DateFormatter().date(from: "2027-01-10T12:00:00Z"))
        XCTAssertTrue(profile.canUseCloud)
        XCTAssertFalse(profile.syncEnabled)
    }

    func testErrorCodesFromContract() {
        XCTAssertEqual(HumAPIError.from(status: 402, body: json(["error": "trial_over"])), .trialOver)
        XCTAssertEqual(HumAPIError.from(status: 402, body: json(["error": "quota_reached"])), .quotaReached)
        XCTAssertEqual(HumAPIError.from(status: 403, body: json(["error": "no_entitlement"])), .noEntitlement)
        XCTAssertEqual(HumAPIError.from(status: 401, body: json(["error": "invalid_token"])), .invalidToken)
        XCTAssertEqual(HumAPIError.from(status: 400, body: json(["error": "invalid_code"])), .invalidCode)
        XCTAssertTrue(HumAPIError.trialOver.isEntitlementRefusal)
        XCTAssertFalse(HumAPIError.invalidToken.isEntitlementRefusal)
    }

    /// Backend review: the extra contract codes.
    func testMoreErrorCodesFromContract() {
        func code(_ status: Int, _ error: String, retryAfter: String? = nil) -> HumAPIError {
            HumAPIError.from(status: status, body: json(["error": error, "message": "x"]), retryAfter: retryAfter)
        }
        XCTAssertEqual(code(429, "busy", retryAfter: "2"), .busy(retryAfter: 2))
        XCTAssertEqual(code(409, "conflict"), .conflict)
        XCTAssertEqual(code(413, "too_large"), .tooLarge)
        XCTAssertEqual(code(502, "upstream"), .upstream)
        XCTAssertEqual(code(503, "offline"), .offline)
        XCTAssertEqual(code(503, "trial_paused"), .trialPaused)
        XCTAssertEqual(code(403, "history_disabled"), .historyDisabled)
        XCTAssertEqual(code(403, "no_entitlement"), .noEntitlement)
        XCTAssertEqual(code(404, "no_subscription"), .noSubscription)
        XCTAssertTrue(HumAPIError.trialPaused.isEntitlementRefusal, "trials paused: use the Mac's model")
        XCTAssertFalse(HumAPIError.historyDisabled.isEntitlementRefusal, "history off never pauses Hum Cloud")
        XCTAssertTrue(HumAPIError.offline.isTemporaryOutage)
        XCTAssertTrue(HumAPIError.upstream.isTemporaryOutage)
        XCTAssertFalse(HumAPIError.tooLarge.isTemporaryOutage)
        XCTAssertFalse(HumAPIError.trialPaused.isTemporaryOutage)
    }

    func testBusyIsRetriedWithBackoffThenGivesUp() async throws {
        var api = HumAPI(session: HumStubProtocol.session, baseURL: devBase)
        api.busyRetryDelays = [0.01, 0.01]
        var calls = 0
        HumStubProtocol.handler = { _, _ in
            calls += 1
            return calls < 3 ? (429, json(["error": "busy"])) : (200, meJSON())
        }
        let me = try await api.me(token: "t")
        XCTAssertEqual(me.profile.email, "anna@example.com")
        XCTAssertEqual(HumStubProtocol.requests.count, 3)

        HumStubProtocol.reset()
        HumStubProtocol.handler = { _, _ in (429, json(["error": "busy"])) }
        do {
            _ = try await api.me(token: "t")
            XCTFail("expected busy")
        } catch let error as HumAPIError {
            XCTAssertEqual(error, .busy(retryAfter: nil))
        }
        XCTAssertEqual(HumStubProtocol.requests.count, 3, "two retries, then give up")
    }

    /// Backend review: after a rotation the old token stays until the new one has worked.
    func testRotatedTokenKeepsTheOldOneUntilTheNewOneWorks() async throws {
        store.save(HumDeviceCredential(token: "old", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (200, meJSON(rotated: "new")) }
        await account.refresh()
        XCTAssertEqual(store.read(), HumDeviceCredential(token: "new", expiresAt: nil, previousToken: "old"))

        // The new token is refused: the old one still works, so the Mac goes back to it.
        HumStubProtocol.reset()
        HumStubProtocol.handler = { request, _ in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer new" ? (401, json(["error": "invalid_token"])) : (200, meJSON())
        }
        await account.refresh()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(store.read(), HumDeviceCredential(token: "old", expiresAt: nil))

        // A later rotation whose new token works drops the old one.
        HumStubProtocol.handler = { _, _ in (200, meJSON(rotated: "newer")) }
        await account.refresh()
        HumStubProtocol.handler = { _, _ in (200, meJSON()) }
        await account.refresh()
        XCTAssertEqual(store.read(), HumDeviceCredential(token: "newer", expiresAt: nil))
    }

    /// Backend review: 404 `no_subscription` (nothing to manage yet) opens checkout instead.
    func testManageWithoutSubscriptionOpensCheckout() async throws {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(plan: "trial"), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/portal"
                ? (404, json(["error": "no_subscription", "message": "x"]))
                : (200, json(["url": "https://sandbox.polar.sh/checkout/2"]))
        }
        await account.openPortal()
        XCTAssertEqual(opened.map(\.absoluteString), ["https://sandbox.polar.sh/checkout/2"])
        XCTAssertEqual(HumStubProtocol.requests.map(\.url.path), ["/v1/portal", "/v1/checkout"])
        XCTAssertFalse(account.cloudUnreachable)
    }

    /// PR review: the cached profile keeps its dates across a restart.
    func testCachedProfileKeepsItsDates() async throws {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        HumStubProtocol.handler = { _, _ in (200, meJSON()) }
        await account.refresh()
        let restored = makeAccount { $0 }
        XCTAssertEqual(restored.profile, account.profile)
        XCTAssertEqual(restored.profile?.usage.resetsAt, Date(timeIntervalSince1970: 1_798_977_600))
        XCTAssertEqual(restored.profile?.periodEnd, Date(timeIntervalSince1970: 1_798_977_600))
    }

    /// PR review: a token rotated by the first `/v1/me` after sign-in is kept.
    func testSignInKeepsATokenRotatedRightAway() async {
        let account = makeAccount { self.callback(for: $0) }
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/devices/redeem"
                ? (200, json(["token": "tok-1", "expiresAt": 1_900_000_000_000])) : (200, meJSON(rotated: "tok-2"))
        }
        await account.signIn()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(store.read()?.token, "tok-2")
        XCTAssertEqual(store.read()?.previousToken, "tok-1")
        XCTAssertEqual(store.read()?.expiresAt, Date(timeIntervalSince1970: 1_900_000_000))
    }

    /// PR review: if the profile can't load right after sign-in, the next refresh finishes it.
    func testSignInFinishesWhenTheProfileLoadsLater() async {
        let account = makeAccount { self.callback(for: $0) }
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/devices/redeem" ? (200, json(["token": "tok-1"])) : (503, json(["error": "offline"]))
        }
        await account.signIn()
        XCTAssertFalse(account.isSignedIn)
        XCTAssertTrue(account.awaitingProfile)
        XCTAssertEqual(store.read()?.token, "tok-1", "the token is kept")

        HumStubProtocol.handler = { _, _ in (200, meJSON()) }
        await account.refresh()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertFalse(account.awaitingProfile)
        XCTAssertNil(account.signInProblem)
    }

    func testFailedSecondSignInKeepsTheOriginalProfileRetry() async {
        let account = makeAccount { self.callback(for: $0) }
        HumStubProtocol.handler = { request, _ in
            request.url?.path == "/v1/devices/redeem" ? (200, json(["token": "original"])) : (503, Data())
        }
        await account.signIn()
        XCTAssertTrue(account.awaitingProfile)

        HumStubProtocol.handler = { _, _ in (400, json(["error": "invalid_code"])) }
        await account.signIn()
        XCTAssertTrue(account.awaitingProfile)
        XCTAssertEqual(store.read()?.token, "original")

        HumStubProtocol.handler = { _, _ in (200, meJSON()) }
        await account.refresh()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertFalse(account.awaitingProfile)
    }

    func testStalePortalRepliesCannotOpenCheckoutOrSignOutTheNewAccount() async {
        for status in [401, 404, 200] {
            opened = []
            HumStubProtocol.reset()
            store.save(HumDeviceCredential(token: "original", expiresAt: nil))
            suite.set(meJSON(), forKey: HumAccount.profileKey)
            let account = makeAccount { self.callback(for: $0) }
            let gate = HumHeldResponse()
            HumStubProtocol.holdResponse = { $0.url?.path == "/v1/portal" ? gate : nil }
            HumStubProtocol.handler = { request, _ in
                switch request.url?.path {
                case "/v1/portal":
                    return (status, json(["error": "no_subscription", "url": "https://sandbox.polar.sh/portal"]))
                case "/v1/devices/redeem": return (200, json(["token": "replacement"]))
                case "/v1/me": return (200, meJSON(email: "bo@example.com"))
                default: return (204, Data())
                }
            }
            let portal = Task { await account.openPortal() }
            await fulfillment(of: [gate.started], timeout: 5)
            await account.signOut()
            await account.signIn()
            gate.release()
            await portal.value
            XCTAssertEqual(account.profile?.email, "bo@example.com")
            XCTAssertEqual(store.read()?.token, "replacement")
            XCTAssertTrue(opened.isEmpty)
            XCTAssertFalse(HumStubProtocol.requests.contains { $0.url.path == "/v1/checkout" })
        }
    }

    func testRetryAfterIgnoresNegativeAndNonFiniteDelays() {
        for header in ["-1", "-1e100", "NaN", "inf", "1e1000"] {
            XCTAssertEqual(HumAPIError.from(status: 429, body: Data(), retryAfter: header), .busy(retryAfter: nil))
        }
        XCTAssertEqual(HumAPIError.from(status: 429, body: Data(), retryAfter: "2"), .busy(retryAfter: 2))
    }

    /// PR review: a refresh that returns after sign-out must not bring the account back.
    func testRefreshFinishingAfterSignOutIsDropped() async {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        let gate = HumHeldResponse()
        HumStubProtocol.holdResponse = { $0.url?.path == "/v1/me" ? gate : nil }
        HumStubProtocol.handler = { request, _ in
            request.url?.path == "/v1/me" ? (200, meJSON(rotated: "late")) : (204, Data())
        }
        let refresh = Task { await account.refresh() }
        await fulfillment(of: [gate.started], timeout: 5)
        await account.signOut()
        gate.release()
        await refresh.value
        XCTAssertFalse(account.isSignedIn)
        XCTAssertNil(account.profile)
        XCTAssertNil(suite.data(forKey: HumAccount.profileKey), "no profile written back")
        XCTAssertNil(store.read(), "no late token saved")
    }

    /// Backend review: 503 `trial_paused` uses the Mac's model with its own line, not "trial over".
    func testTrialsPausedIsNotTrialOver() {
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
        suite.set(meJSON(plan: "trial"), forKey: HumAccount.profileKey)
        let account = makeAccount { $0 }
        XCTAssertTrue(HumCloudAccess.isUsable())
        account.noteCloudResult(.refused(.trialPaused))
        XCTAssertFalse(HumCloudAccess.isUsable(), "this Mac's model for now")
        XCTAssertEqual(account.consumeRecorderNotice(), "Hum Cloud trials are paused for now. Hum uses your Mac's model.")
        XCTAssertEqual(account.profile?.plan, .trial, "the plan is untouched")
        XCTAssertNil(account.profile?.notice)
    }
}

// MARK: - Hum Cloud routing, transcription and polish

@MainActor
final class HumCloudRoutingTests: XCTestCase {
    private var savedSession: URLSession!

    override func setUp() async throws {
        HumStubProtocol.reset()
        savedSession = HumNetwork.session
        HumNetwork.session = HumStubProtocol.session
        HumDeviceTokenStore.live.save(HumDeviceCredential(token: "device-tok", expiresAt: nil))
        HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true)
    }

    override func tearDown() async throws {
        HumDeviceTokenStore.live.delete()
        HumNetwork.session = savedSession
        HumCloudAccess.state = .init()
        HumStubProtocol.reset()
    }

    private func inputs(mode: TranscriptionMode, humCloud: Bool, local: Bool = true, configured: Bool = true) -> TranscriptionRouter.Inputs {
        TranscriptionRouter.Inputs(
            mode: mode, localAvailable: local, remoteProvider: humCloud ? .humCloud : .openRouter,
            remoteConfigured: configured, networkAvailable: true, availableRAMGB: 16, localFootprintGB: 1,
            cpuLoadPerCore: 0.1, remoteFallsBackToLocal: humCloud)
    }

    func testHumCloudFallsBackToThisMacEvenInCloudMode() {
        XCTAssertEqual(TranscriptionRouter.resolveChain(inputs(mode: .remoteOnly, humCloud: true)), [.humCloud, .localWhisper])
        // Own keys keep today's behaviour: cloud only.
        XCTAssertEqual(TranscriptionRouter.resolveChain(inputs(mode: .remoteOnly, humCloud: false)), [.openRouter])
        // Hours used or signed out: straight to the Mac's model.
        XCTAssertEqual(TranscriptionRouter.resolveChain(inputs(mode: .remoteOnly, humCloud: true, configured: false)), [.localWhisper])
    }

    func testHumCloudIsFirstAndHasNoKeyOrPrice() {
        XCTAssertEqual(RemoteProvider.allCases.first, .humCloud)
        XCTAssertNil(RemoteProvider.humCloud.aiProvider)
        let model = try! XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        XCTAssertEqual(model.id, RemoteTranscriptionModel.humCloudID)
        XCTAssertEqual(model.apiModelID, "openai/gpt-transcribe")
        XCTAssertNil(model.pricePerMinuteUSD)
        XCTAssertTrue(model.supportsDictationHints)
        // Looking up the OpenRouter id still finds the OpenRouter model.
        XCTAssertEqual(RemoteTranscriptionModel.model(id: "openai/gpt-transcribe")?.provider, .openRouter)
    }

    func testRelayRequestIsTheOpenRouterRequestWithDeviceToken() throws {
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        let client = RemoteTranscriptionClient(provider: .humCloud, model: model)
        let request = try client.makeRequest(key: "device-tok", audioData: Data([1, 2]), filename: "a.m4a", language: "sv", dictionary: "Hum")
        XCTAssertEqual(request.url, HumBackend.endpoint("/v1/transcribe"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-tok")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "openai/gpt-transcribe")
        XCTAssertNotNil(body["input_audio"])

        let openRouter = RemoteTranscriptionClient(provider: .openRouter, model: RemoteTranscriptionModel.model(id: "openai/gpt-transcribe")!)
        let same = try openRouter.makeRequest(key: "k", audioData: Data([1, 2]), filename: "a.m4a", language: "sv", dictionary: "Hum")
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: same.httpBody!) as? NSDictionary,
            body as NSDictionary, "same body as OpenRouter")
    }

    func testTranscribeThroughRelay() async throws {
        let wav = try makeWav(seconds: 1)
        defer { try? FileManager.default.removeItem(at: wav) }
        HumStubProtocol.handler = { _, _ in (200, json(["text": "Hej Hum"])) }
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        let outcome = try await RemoteTranscriptionClient(provider: .humCloud, model: model)
            .transcribeDetailed(audioFile: wav, language: "auto")
        XCTAssertEqual(outcome.text, "Hej Hum")
        XCTAssertEqual(outcome.provider, .humCloud)
        XCTAssertNil(outcome.estimatedCostUSD)
        let sent = try XCTUnwrap(HumStubProtocol.requests.first)
        XCTAssertEqual(sent.url.path, "/v1/transcribe")
        XCTAssertEqual(sent.headers["Authorization"], "Bearer device-tok")
    }

    func testRelayRefusalsAreTypedAndNotRetried() async throws {
        let wav = try makeWav(seconds: 1)
        defer { try? FileManager.default.removeItem(at: wav) }
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        for (status, code, expected) in [
            (402, "quota_reached", HumAPIError.quotaReached), (402, "trial_over", .trialOver),
            (403, "no_entitlement", .noEntitlement), (401, "invalid_token", .invalidToken),
        ] {
            HumStubProtocol.reset()
            HumStubProtocol.handler = { _, _ in (status, json(["error": code, "message": "x"])) }
            do {
                _ = try await RemoteTranscriptionClient(provider: .humCloud, model: model)
                    .transcribeDetailed(audioFile: wav, language: "auto")
                XCTFail("expected \(code)")
            } catch let RemoteTranscriptionClient.ClientError.humCloud(error) {
                XCTAssertEqual(error, expected)
                XCTAssertEqual(HumStubProtocol.requests.count, 1, "\(code) is not retried")
                let failure = RemoteTranscriptionClient.ClientError.humCloud(error)
                XCTAssertFalse(failure.allowsBackgroundRetry)
                if case .refused(let reported)? = TranscriptionCoordinator.humCloudResult(for: failure) {
                    XCTAssertEqual(reported, expected)
                } else {
                    XCTFail("\(code) should switch to the Mac's model")
                }
            }
        }
        XCTAssertEqual(
            TranscriptionCoordinator.humCloudResult(for: RemoteTranscriptionClient.ClientError.network("x", transient: true)).map { "\($0)" },
            "unreachable")
    }

    /// Backend review: 413, 502 and 503 go to the Mac's model at once (no WAV re-upload, no
    /// waiting); outages keep the recording for a later retry.
    func testRelayOutagesFallBackToThisMac() async throws {
        let wav = try makeWav(seconds: 1)
        defer { try? FileManager.default.removeItem(at: wav) }
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        let cases: [(Int, String, HumAPIError, retryLater: Bool, result: String?)] = [
            (413, "too_large", .tooLarge, false, nil),
            (502, "upstream", .upstream, true, "unreachable"),
            (503, "offline", .offline, true, "unreachable"),
            (503, "trial_paused", .trialPaused, false, "refused(speaktype.HumAPIError.trialPaused)"),
        ]
        for (status, code, expected, retryLater, result) in cases {
            HumStubProtocol.reset()
            HumStubProtocol.handler = { _, _ in (status, json(["error": code, "message": "x"])) }
            do {
                _ = try await RemoteTranscriptionClient(provider: .humCloud, model: model)
                    .transcribeDetailed(audioFile: wav, language: "auto")
                XCTFail("expected \(code)")
            } catch let RemoteTranscriptionClient.ClientError.humCloud(error) {
                XCTAssertEqual(error, expected)
                XCTAssertEqual(HumStubProtocol.requests.count, 1, "\(code): one request, then the Mac's model")
                let failure = RemoteTranscriptionClient.ClientError.humCloud(error)
                XCTAssertEqual(failure.allowsBackgroundRetry, retryLater, code)
                XCTAssertEqual(TranscriptionCoordinator.humCloudResult(for: failure).map { "\($0)" }, result, code)
            }
        }
    }

    func testRelayBusyIsRetried() async throws {
        let wav = try makeWav(seconds: 1)
        defer { try? FileManager.default.removeItem(at: wav) }
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        var calls = 0
        HumStubProtocol.handler = { _, _ in
            calls += 1
            return calls == 1 ? (429, json(["error": "busy"])) : (200, json(["text": "Hej"]))
        }
        let outcome = try await RemoteTranscriptionClient(provider: .humCloud, model: model)
            .transcribeDetailed(audioFile: wav, language: "auto")
        XCTAssertEqual(outcome.text, "Hej")
        XCTAssertEqual(HumStubProtocol.requests.count, 2)
    }

    /// PR review: while Hum Cloud is paused, polish isn't sent at all.
    func testPolishSkipsHumCloudWhilePaused() async {
        HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true, suspendedUntil: .now.addingTimeInterval(600))
        HumStubProtocol.handler = { _, _ in (200, json(["choices": [["message": ["content": "x"]]]])) }
        do {
            _ = try await RemoteCleanupClient.cleanup(provider: .humCloud, modelID: "x", transcript: "hello")
            XCTFail("expected no polish")
        } catch {}
        XCTAssertTrue(HumStubProtocol.requests.isEmpty)
    }

    func testPolishThroughRelay() async throws {
        HumStubProtocol.handler = { _, _ in
            (200, json(["choices": [["message": ["content": "Hello there."], "finish_reason": "stop"]]]))
        }
        let text = try await RemoteCleanupClient.cleanup(provider: .humCloud, modelID: "ignored/model", transcript: "hello there")
        XCTAssertEqual(text, "Hello there.")
        let sent = try XCTUnwrap(HumStubProtocol.requests.first)
        XCTAssertEqual(sent.url, HumBackend.endpoint("/v1/polish"))
        XCTAssertEqual(sent.headers["Authorization"], "Bearer device-tok")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, CleanupModel.defaultModelID, "Hum picks the polish model")
        XCTAssertNotNil(body["messages"])

        HumStubProtocol.handler = { _, _ in (402, json(["error": "quota_reached"])) }
        // The app's own account reacts to the first result and republishes its state; put the
        // test's signed-in state back before the second call.
        try await Task.sleep(for: .milliseconds(100))
        HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true)
        do {
            _ = try await RemoteCleanupClient.cleanup(provider: .humCloud, modelID: "x", transcript: "hello")
            XCTFail("expected quota error")
        } catch RemoteCleanupClient.CleanupError.humCloud(let error) {
            XCTAssertEqual(error, .quotaReached)
        }
    }

    func testCloudClientsRetryThePreviousToken() async throws {
        let wav = try makeWav(seconds: 1)
        defer { try? FileManager.default.removeItem(at: wav) }
        let model = try XCTUnwrap(RemoteTranscriptionModel.defaultModel(for: .humCloud))
        let store = HumDeviceTokenStore.live
        let rotated = HumDeviceCredential(token: "new", expiresAt: nil, previousToken: "old")
        for path in ["/v1/transcribe", "/v1/polish"] {
            HumStubProtocol.reset()
            HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true, session: 99)
            XCTAssertTrue(store.save(rotated))
            HumStubProtocol.handler = { request, _ in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer new" { return (401, Data()) }
                if path == "/v1/transcribe" { return (200, json(["text": "Hello"])) }
                return (200, json(["choices": [["message": ["content": "Hello"]]]]))
            }
            if path == "/v1/transcribe" {
                let result = try await RemoteTranscriptionClient(provider: .humCloud, model: model)
                    .transcribeDetailed(audioFile: wav, language: "en")
                XCTAssertEqual(result.text, "Hello")
            } else {
                let result = try await RemoteCleanupClient.cleanup(provider: .humCloud, modelID: "x", transcript: "hello")
                XCTAssertEqual(result, "Hello")
            }
            XCTAssertEqual(HumStubProtocol.requests.map { $0.url.path }, [path, path])
            XCTAssertEqual(HumStubProtocol.requests.compactMap { $0.headers["Authorization"] }, ["Bearer new", "Bearer old"])
            XCTAssertEqual(store.read()?.token, "old")
            XCTAssertNil(store.read()?.previousToken)
        }
    }

    func testHumCloudPolishNeedsAUsableAccount() {
        XCTAssertTrue(CleanupProvider.humCloud.hasKey())
        HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: true, suspendedUntil: Date().addingTimeInterval(60))
        XCTAssertFalse(CleanupProvider.humCloud.hasKey())
        HumCloudAccess.state = .init()
        XCTAssertFalse(CleanupProvider.humCloud.hasKey())
    }

    private func makeWav(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hum-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.int16ChannelData![0]
        for i in 0..<Int(frames) { samples[i] = Int16(sin(Double(i) * 2 * .pi * 220 / 16_000) * 6_000) }
        try file.write(from: buffer)
        return url
    }
}

// MARK: - Sync

@MainActor
final class HumSyncEngineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 2_000)
    private let t2 = Date(timeIntervalSince1970: 3_000)

    func testAllowlistNeverSyncsKeysConsentMicOrModels() {
        let keys = HumSyncEngine.allowlist.map(\.localKey).joined(separator: " ").lowercased()
        for forbidden in ["consent", "apikey", "api_key", "model", "microphone", "device", "provider"] {
            XCTAssertFalse(keys.contains(forbidden), forbidden)
        }
        XCTAssertEqual(Set(HumSyncEngine.allowlist.map(\.remoteKey)),
                       ["hotkey", "spokenLanguage", "polishEnabled", "polishStyle", "removeFillerWords"])
    }

    func testNewestChangePerEntryWins() {
        var local = HumSyncDocument()
        local.settings["hotkey"] = .init(value: .string("fn"), updatedAt: t2)
        local.settings["polishStyle"] = .init(value: .string("clean"), updatedAt: t0)
        var remote = HumSyncDocument()
        remote.settings["hotkey"] = .init(value: .string("rightCommand"), updatedAt: t1)
        remote.settings["polishStyle"] = .init(value: .string("message"), updatedAt: t1)
        remote.settings["removeFillerWords"] = .init(value: .bool(false), updatedAt: t0)
        let merged = HumSyncEngine.merge(local: local, remote: remote)
        XCTAssertEqual(merged.settings["hotkey"]?.value, .string("fn"), "local edit is newer")
        XCTAssertEqual(merged.settings["polishStyle"]?.value, .string("message"), "remote edit is newer")
        XCTAssertEqual(merged.settings["removeFillerWords"]?.value, .bool(false))
        let out = HumSyncEngine.outgoing(local: local, remote: remote)
        XCTAssertEqual(Set(out.settings.keys), ["hotkey"], "only what the account lacks is pushed")
    }

    func testTieGoesToTheAccount() {
        var local = HumSyncDocument(); local.settings["hotkey"] = .init(value: .string("fn"), updatedAt: t1)
        var remote = HumSyncDocument(); remote.settings["hotkey"] = .init(value: .string("f13"), updatedAt: t1)
        XCTAssertEqual(HumSyncEngine.merge(local: local, remote: remote).settings["hotkey"]?.value, .string("f13"))
    }

    func testDeletedWordsStayDeleted() {
        var local = HumSyncDocument()
        local.dictionary["Kubernetes"] = .init(deleted: false, updatedAt: t0)
        var remote = HumSyncDocument()
        remote.dictionary["Kubernetes"] = .init(deleted: true, updatedAt: t1)
        remote.dictionary["OpenRouter"] = .init(deleted: false, updatedAt: t1)
        let merged = HumSyncEngine.merge(local: local, remote: remote)
        let text = HumSyncEngine.dictionaryText(current: "Hum\nKubernetes", merged: merged)
        XCTAssertEqual(HumSyncEngine.words(in: text), ["OpenRouter"], "Hum was never synced, so it is not kept by merge")
    }

    func testStampingFindsAddedRemovedAndChanged() {
        var known = HumSyncDocument()
        known.settings["hotkey"] = .init(value: .string("fn"), updatedAt: t0)
        known.dictionary["Hum"] = .init(deleted: false, updatedAt: t0)
        known.dictionary["Old"] = .init(deleted: false, updatedAt: t0)
        let (doc, changed) = HumSyncEngine.stampLocalChanges(
            known: known, values: ["hotkey": .string("f13"), "polishEnabled": .bool(true)],
            dictionaryText: "Hum\nNew word\n\nhum", now: t2)
        XCTAssertTrue(changed)
        XCTAssertEqual(doc.settings["hotkey"], .init(value: .string("f13"), updatedAt: t2))
        XCTAssertEqual(doc.settings["polishEnabled"]?.updatedAt, t2)
        XCTAssertEqual(doc.dictionary["Hum"]?.updatedAt, t0, "unchanged word keeps its time")
        XCTAssertEqual(doc.dictionary["New word"], .init(deleted: false, updatedAt: t2))
        XCTAssertEqual(doc.dictionary["Old"], .init(deleted: true, updatedAt: t2))

        let (_, again) = HumSyncEngine.stampLocalChanges(
            known: doc, values: ["hotkey": .string("f13"), "polishEnabled": .bool(true)],
            dictionaryText: "Hum\nNew word", now: t2.addingTimeInterval(5))
        XCTAssertFalse(again, "no edits, nothing to push")
    }

    func testMergedDictionaryKeepsOrderAndAppendsNewWords() {
        var merged = HumSyncDocument()
        merged.dictionary["B"] = .init(deleted: false, updatedAt: t0)
        merged.dictionary["A"] = .init(deleted: false, updatedAt: t0)
        merged.dictionary["C"] = .init(deleted: false, updatedAt: t2)
        merged.dictionary["D"] = .init(deleted: false, updatedAt: t1)
        XCTAssertEqual(HumSyncEngine.dictionaryText(current: "B\nA", merged: merged), "B\nA\nD\nC")
    }

    func testKeepThisMacOverridesTheAccount() {
        var local = HumSyncDocument()
        local.settings["hotkey"] = .init(value: .string("fn"), updatedAt: t0)
        local.dictionary["Hum"] = .init(deleted: false, updatedAt: t0)
        var remote = HumSyncDocument()
        remote.settings["hotkey"] = .init(value: .string("f13"), updatedAt: t1)
        remote.dictionary["Other"] = .init(deleted: false, updatedAt: t1)
        let kept = HumSyncEngine.keepThisMac(local: local, remote: remote, now: t2)
        let merged = HumSyncEngine.merge(local: kept, remote: remote)
        XCTAssertEqual(merged.settings["hotkey"]?.value, .string("fn"))
        XCTAssertEqual(merged.dictionary["Other"]?.deleted, true)
        XCTAssertEqual(merged.dictionary["Hum"]?.deleted, false)
    }

    func testReadAndWriteOnlyMatchingTypes() {
        let name = "com.ludvighedin.speaktype.tests.sync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("rightCommand", forKey: "selectedHotkey")
        defaults.set(false, forKey: WritingPolishUserDefaults.enabledKey)
        let values = HumSyncEngine.readValues(defaults)
        XCTAssertEqual(values["hotkey"], .string("rightCommand"))
        XCTAssertEqual(values["polishEnabled"], .bool(false))
        HumSyncEngine.writeValue(.bool(true), remoteKey: "hotkey", to: defaults)
        XCTAssertEqual(defaults.string(forKey: "selectedHotkey"), "rightCommand", "wrong type ignored")
        HumSyncEngine.writeValue(.string("message"), remoteKey: "polishStyle", to: defaults)
        XCTAssertEqual(defaults.string(forKey: WritingPolishUserDefaults.presetKey), "message")
    }

    /// PR review: "Polar" and "polar" are one word; the newest change wins.
    func testDictionaryMergeIgnoresCapitals() {
        let local = HumSyncDocument(dictionary: ["Polar": HumSyncWord(deleted: false, updatedAt: Date(timeIntervalSince1970: 1))])
        let remote = HumSyncDocument(dictionary: ["polar": HumSyncWord(deleted: true, updatedAt: Date(timeIntervalSince1970: 2))])
        let merged = HumSyncEngine.merge(local: local, remote: remote)
        XCTAssertEqual(merged.dictionary.count, 1)
        XCTAssertEqual(HumSyncEngine.dictionaryText(current: "Polar", merged: merged), "")
        XCTAssertTrue(HumSyncEngine.outgoing(local: local, remote: remote).dictionary.isEmpty, "the newer deletion stands")
    }

    /// PR review: a custom hotkey travels with its key; "custom" alone never replaces a working hotkey.
    func testCustomHotkeySyncsWithItsKey() {
        let name = "com.ludvighedin.speaktype.tests.hotkey.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("custom", forKey: "selectedHotkey")
        defaults.set(50, forKey: CustomShortcutStorage.keyCodeKey)
        defaults.set(1_048_576, forKey: CustomShortcutStorage.modifiersKey)
        let value = HumSyncEngine.readValues(defaults)["hotkey"]
        XCTAssertEqual(value, .object(["preset": .string("custom"), "keyCode": .number(50), "modifiers": .number(1_048_576)]))
        XCTAssertEqual(String(data: try! JSONEncoder().encode(value!), encoding: .utf8)!.contains("\"keyCode\":50"), true)

        let otherName = name + ".b"
        let other = UserDefaults(suiteName: otherName)!
        defer { other.removePersistentDomain(forName: otherName) }
        other.set("fn", forKey: "selectedHotkey")
        HumSyncEngine.writeValue(.string("custom"), remoteKey: "hotkey", to: other)
        XCTAssertEqual(other.string(forKey: "selectedHotkey"), "fn", "no key to go with it: keep the working hotkey")
        HumSyncEngine.writeValue(value!, remoteKey: "hotkey", to: other)
        XCTAssertEqual(other.string(forKey: "selectedHotkey"), "custom")
        XCTAssertEqual(other.integer(forKey: CustomShortcutStorage.keyCodeKey), 50)
        XCTAssertEqual(other.integer(forKey: CustomShortcutStorage.modifiersKey), 1_048_576)

        // Security review: out-of-range or fractional values from another Mac are ignored, and
        // only the shortcut modifiers are kept.
        for bad in [-1.0, 70_000, 1.5, .infinity] {
            HumSyncEngine.writeValue(.object(["preset": .string("custom"), "keyCode": .number(bad)]), remoteKey: "hotkey", to: other)
            XCTAssertEqual(other.integer(forKey: CustomShortcutStorage.keyCodeKey), 50, "\(bad) ignored")
        }
        HumSyncEngine.writeValue(.object(["preset": .string("custom"), "keyCode": .number(12), "modifiers": .number(Double(1_048_576 | 65_536))]),
                                 remoteKey: "hotkey", to: other)
        XCTAssertEqual(other.integer(forKey: CustomShortcutStorage.modifiersKey), 1_048_576, "Caps Lock bit dropped")
    }

    func testIncomingHotkeysCannotReplaceTheLocalMeetingShortcut() {
        let name = "com.ludvighedin.speaktype.tests.hotkey.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("fn", forKey: "selectedHotkey")
        defaults.set(50, forKey: CustomShortcutStorage.keyCodeKey)
        let meeting = KeyboardShortcuts.Shortcut(.m, modifiers: [.control, .option])
        let modifiers = NSEvent.ModifierFlags([.control, .option]).rawValue
        HumSyncEngine.writeValue(.object([
            "preset": .string("custom"), "keyCode": .number(Double(meeting.carbonKeyCode)), "modifiers": .number(Double(modifiers)),
        ]), remoteKey: "hotkey", to: defaults, meetingShortcut: meeting)
        HumSyncEngine.writeValue(.string("f13"), remoteKey: "hotkey", to: defaults,
                                 meetingShortcut: .init(.f13, modifiers: [.control]))
        XCTAssertEqual(defaults.string(forKey: "selectedHotkey"), "fn")
        XCTAssertEqual(defaults.integer(forKey: CustomShortcutStorage.keyCodeKey), 50)
    }

    func testWireFormatUsesEpochMilliseconds() throws {
        var doc = HumSyncDocument()
        doc.settings["hotkey"] = .init(value: .string("fn"), updatedAt: Date(timeIntervalSince1970: 12.5))
        doc.dictionary["Hum"] = .init(deleted: true, updatedAt: Date(timeIntervalSince1970: 3))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any])
        let hotkey = (object["settings"] as? [String: [String: Any]])?["hotkey"]
        XCTAssertEqual(hotkey?["updatedAt"] as? Double, 12_500)
        XCTAssertEqual(hotkey?["value"] as? String, "fn")
        XCTAssertEqual(try JSONDecoder().decode(HumSyncDocument.self, from: JSONEncoder().encode(doc)), doc)
    }
}

@MainActor
final class HumSyncServiceTests: XCTestCase {
    private var settings: UserDefaults!
    private var meta: UserDefaults!
    private var names: [String] = []
    private var store: HumDeviceTokenStore!

    override func setUp() async throws {
        HumStubProtocol.reset()
        names = (0..<2).map { _ in "com.ludvighedin.speaktype.tests.sync.\(UUID().uuidString)" }
        settings = UserDefaults(suiteName: names[0])!
        meta = UserDefaults(suiteName: names[1])!
        store = HumDeviceTokenStore(service: "com.hum.account.SpeakType-Tests.\(UUID().uuidString)")
        store.save(HumDeviceCredential(token: "t", expiresAt: nil))
    }

    override func tearDown() async throws {
        store.delete()
        for name in names { UserDefaults().removePersistentDomain(forName: name) }
        HumStubProtocol.reset()
    }

    private var currentAccount: String? = "anna@example.com"

    private func makeSync(history: [HumHistoryUpload] = [], meetings: HistoryService? = nil) -> HumSync {
        let session = HumStubProtocol.session
        return HumSync(
            makeAPI: { HumAPI(session: session, baseURL: devBase) }, tokenStore: store,
            settings: settings, meta: meta, isEligible: { [unowned self] in currentAccount != nil },
            historyItems: { history }, meetingHistory: { meetings }, accountID: { [unowned self] in currentAccount },
            now: { Date(timeIntervalSince1970: 5_000) })
    }

    func testMeetingSyncPullsPagesWithoutAudioAndPushesLocalEditsAndDeletion() async throws {
        XCTAssertTrue(AppStorageIsolation.isRunningTests)
        XCTAssertEqual(AppStorageIsolation.supportFolderName, "SpeakType-Tests")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let recovery = DictationRecoveryStore(directory: folder)
        let suite = "com.ludvighedin.speaktype.tests.meetings.\(UUID().uuidString)"
        let history = HistoryService(store: recovery, defaultsSuiteName: suite)
        defer {
            history.flushPendingSavesForTesting()
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        meta.set(true, forKey: HumSync.firstChoiceKey)
        let id = UUID()
        let cloud = HumMeetingNote(clientId: id, title: "Test meeting", transcript: "Meeting transcript",
                                   summary: "Short summary", notes: "Action points", createdAt: 1_000,
                                   durationSeconds: 0, folder: "Team", updatedAt: 2_000, deleted: false)
        HumStubProtocol.handler = { request, _ in
            if request.url!.path == "/v1/sync" {
                return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true]))
            }
            if request.httpMethod == "PUT" { return (204, Data()) }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
            let items = cursor == nil ? [cloud] : []
            let encoded = try! JSONEncoder().encode(items)
            return (200, json(["items": try! JSONSerialization.jsonObject(with: encoded),
                               "cursor": cursor == nil ? "a+b" as Any : NSNull()]))
        }
        let sync = makeSync(meetings: history)
        await sync.syncNow()
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.url.path == "/v1/sync/meetings" })
        await sync.setHistoryEnabled(true)
        let imported = try XCTUnwrap(history.items.first { $0.id == id })
        XCTAssertTrue(imported.isMeeting == true)
        XCTAssertFalse(imported.hasAudio)
        XCTAssertNil(imported.audioFileURL)
        XCTAssertEqual(imported.summary, cloud.summary)
        XCTAssertEqual(imported.meetingDetails?.notes, cloud.notes)
        XCTAssertEqual(imported.meetingDetails?.title, cloud.title)
        XCTAssertTrue(HumStubProtocol.requests.contains { $0.url.query?.contains("cursor=a+b") == true })

        await history.setSummary("Updated summary", for: id)
        await sync.syncNow()
        let edit = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" && $0.url.path == "/v1/sync/meetings" })
        let edited = try XCTUnwrap(JSONDecoder().decode([String: [HumMeetingNote]].self, from: edit.body)["items"]?.first)
        XCTAssertEqual(edited.summary, "Updated summary")
        XCTAssertGreaterThan(edited.updatedAt, cloud.updatedAt)

        await history.deleteItem(id: id)
        await sync.syncNow()
        let removal = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" && $0.url.path == "/v1/sync/meetings" })
        let tombstone = try XCTUnwrap(JSONDecoder().decode([String: [HumMeetingNote]].self, from: removal.body)["items"]?.first)
        XCTAssertTrue(tombstone.deleted)
        XCTAssertGreaterThan(tombstone.updatedAt, edited.updatedAt)
        XCTAssertTrue(history.items.isEmpty)

        var restored = cloud
        restored.updatedAt = tombstone.updatedAt + 1
        let restoredBody = try JSONSerialization.jsonObject(with: JSONEncoder().encode([restored]))
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/sync"
                ? (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true]))
                : (200, json(["items": restoredBody, "cursor": NSNull()]))
        }
        await sync.syncNow()
        XCTAssertEqual(history.items.first?.id, id, "a genuinely newer version can restore a deleted meeting")

        var remoteDelete = restored
        remoteDelete.deleted = true
        let deletionBody = try JSONSerialization.jsonObject(with: JSONEncoder().encode([remoteDelete]))
        HumStubProtocol.handler = { request, _ in
            request.url!.path == "/v1/sync"
                ? (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true]))
                : (200, json(["items": deletionBody, "cursor": NSNull()]))
        }
        await sync.syncNow()
        XCTAssertTrue(history.items.isEmpty, "a remote deletion wins a timestamp tie")
    }

    func testMeetingWireFieldsReadLocalSidecarsAndIncludeExplicitNulls() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "File summary".write(to: folder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        try "File notes".write(to: folder.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        let item = HistoryItem(id: UUID(), date: .now, transcript: "Transcript", duration: 10,
                               audioFileURL: folder.appendingPathComponent("meeting.wav"), summary: "Fallback", isMeeting: true)
        let note = try HumMeetingSync.read(item)
        XCTAssertEqual(note.summary, "File summary")
        XCTAssertEqual(note.notes, "File notes")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(note)) as? [String: Any]
        XCTAssertEqual(encoded?["clientId"] as? String, item.id.uuidString.lowercased())
        XCTAssertEqual(encoded?["title"] as? NSNull, NSNull())
        XCTAssertNil(encoded?["audioFileURL"])
        var deleted = note
        deleted.deleted = true
        XCTAssertTrue(deleted.wins(over: note))
        XCTAssertFalse(note.wins(over: deleted))
    }

    /// Security review: history opt-in and sync state must never carry over to another account.
    func testSignOutOrOtherAccountForgetsSyncState() {
        let sync = makeSync()
        sync.bindToAccount()
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(["1"], forKey: HumSync.uploadedHistoryKey)
        sync.bindToAccount()
        XCTAssertTrue(meta.bool(forKey: HumSync.firstChoiceKey), "same account keeps its state")

        currentAccount = "bo@example.com"
        sync.accountChanged()
        XCTAssertFalse(meta.bool(forKey: HumSync.firstChoiceKey))
        XCTAssertFalse(meta.bool(forKey: HumSync.historyEnabledKey))
        XCTAssertNil(meta.stringArray(forKey: HumSync.uploadedHistoryKey))
        XCTAssertFalse(sync.historyEnabled)

        meta.set(true, forKey: HumSync.historyEnabledKey)
        currentAccount = nil
        sync.accountChanged()
        XCTAssertFalse(meta.bool(forKey: HumSync.historyEnabledKey), "signing out forgets it too")
        XCTAssertNil(meta.string(forKey: HumSync.accountKey))
    }

    private func remoteJSON(hotkey: String, at ms: Double, words: [String: Bool] = [:], history: Bool? = nil) -> Data {
        var object: [String: Any] = [
            "settings": ["hotkey": ["value": hotkey, "updatedAt": ms]],
            "dictionary": Dictionary(uniqueKeysWithValues: words.map { ($0.key, ["deleted": $0.value, "updatedAt": ms] as [String: Any]) }),
        ]
        if let history { object["historyEnabled"] = history }
        return json(object)
    }

    func testFirstSyncWithEmptyAccountPushesThisMac() async throws {
        settings.set("fn", forKey: "selectedHotkey")
        settings.set("Hum\nKubernetes", forKey: DictationHints.dictionaryKey)
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, json(["settings": [:], "dictionary": [:]])) : (200, body)
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertEqual(sync.status, .synced(Date(timeIntervalSince1970: 5_000)))
        let put = try XCTUnwrap(HumStubProtocol.requests.first { $0.method == "PUT" })
        XCTAssertEqual(put.headers["Authorization"], "Bearer t")
        let sent = try JSONDecoder().decode(HumSyncDocument.self, from: put.body)
        XCTAssertEqual(sent.settings["hotkey"]?.value, .string("fn"))
        XCTAssertEqual(Set(sent.dictionary.keys), ["Hum", "Kubernetes"])
    }

    func testFirstSyncAsksWhenTheAccountHasSettings() async throws {
        settings.set("fn", forKey: "selectedHotkey")
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, self.remoteJSON(hotkey: "f13", at: 1_000, words: ["Polar": false])) : (200, body)
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertEqual(sync.status, .needsFirstChoice)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "PUT" }, "nothing pushed before the choice")
        XCTAssertEqual(settings.string(forKey: "selectedHotkey"), "fn", "nothing changed before the choice")

        await sync.chooseFirstSync(keepThisMac: false)
        XCTAssertEqual(settings.string(forKey: "selectedHotkey"), "f13")
        XCTAssertEqual(settings.string(forKey: DictationHints.dictionaryKey), "Polar")
    }

    func testKeepThisMacPushesLocalOverAccount() async throws {
        settings.set("fn", forKey: "selectedHotkey")
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, self.remoteJSON(hotkey: "f13", at: 1_000)) : (200, body)
        }
        let sync = makeSync()
        await sync.syncNow()
        await sync.chooseFirstSync(keepThisMac: true)
        XCTAssertEqual(settings.string(forKey: "selectedHotkey"), "fn")
        let put = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" })
        XCTAssertEqual(try JSONDecoder().decode(HumSyncDocument.self, from: put.body).settings["hotkey"]?.value, .string("fn"))
    }

    func testPullAppliesNewerRemoteChange() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        settings.set("fn", forKey: "selectedHotkey")
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, self.remoteJSON(hotkey: "rightOption", at: 9_000_000)) : (200, body)
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertEqual(settings.string(forKey: "selectedHotkey"), "rightOption")
    }

    /// Code review: an edit made while a sync request is out must survive the result.
    func testEditDuringSyncIsNotOverwritten() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        settings.set("fn", forKey: "selectedHotkey")
        settings.set("Hum", forKey: DictationHints.dictionaryKey)
        let settings = self.settings!
        HumStubProtocol.handler = { request, body in
            if request.httpMethod == "GET" {
                // The user changes the hotkey and adds a word while the request is out.
                settings.set("f19", forKey: "selectedHotkey")
                settings.set("Hum\nPolar", forKey: DictationHints.dictionaryKey)
                return (200, self.remoteJSON(hotkey: "rightOption", at: 1_000))
            }
            return (200, body)
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertEqual(settings.string(forKey: "selectedHotkey"), "f19")
        XCTAssertEqual(HumSyncEngine.words(in: settings.string(forKey: DictationHints.dictionaryKey) ?? ""), ["Hum", "Polar"])
    }

    func testAccountDictionaryWinsTiesUnlessTheMacActuallyEditedIt() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        let timestamp = Date(timeIntervalSince1970: 5_000)
        let sync = makeSync()
        sync.localDocument = HumSyncDocument(dictionary: ["Polar": HumSyncWord(deleted: true, updatedAt: timestamp)])
        HumStubProtocol.handler = { _, _ in
            (200, json(["settings": [:], "dictionary": ["polar": ["deleted": false, "updatedAt": 5_000_000]]]))
        }
        await sync.syncNow()
        XCTAssertEqual(settings.string(forKey: DictationHints.dictionaryKey), "polar")
        XCTAssertEqual(sync.localDocument.dictionary["polar"]?.deleted, false)
    }

    func testDeleteCannotUseTheNextAccountsCredentialAndPendingDeletesStaySeparate() async {
        let sync = makeSync()
        let gate = HumHeldResponse()
        HumStubProtocol.holdResponse = {
            $0.httpMethod == "PUT" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer t" ? gate : nil
        }
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod {
            case "PUT": return (200, body)
            case "DELETE": return (503, Data())
            default: return (204, Data())
            }
        }
        let delete = Task { await sync.deleteSyncedHistory() }
        await fulfillment(of: [gate.started], timeout: 5)
        currentAccount = "bo@example.com"
        sync.bindToAccount()
        store.save(HumDeviceCredential(token: "bo-token", expiresAt: nil))
        gate.release()
        await delete.value
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "DELETE" })
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com"])
        XCTAssertFalse(sync.isDeletingHistory)

        await sync.setHistoryEnabled(true)
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com"])
        await sync.deleteSyncedHistory()
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com", "bo@example.com"])
        await sync.setHistoryEnabled(true)
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com"])
    }

    func testLateUploadSuccessCannotRestoreDeletedBookkeepingAfterOptingBackIn() async {
        let item = HumHistoryUpload(clientId: "1", text: "dictation", createdAt: 1, appName: nil, wordCount: 1)
        let sync = makeSync(history: [item])
        let gate = HumHeldResponse()
        HumStubProtocol.holdResponse = { $0.httpMethod == "POST" ? gate : nil }
        HumStubProtocol.handler = { request, body in request.httpMethod == "PUT" ? (200, body) : (204, Data()) }
        let upload = Task { await sync.setHistoryEnabled(true) }
        await fulfillment(of: [gate.started], timeout: 5)
        await sync.deleteSyncedHistory()
        sync.historyItems = { [] }
        await sync.setHistoryEnabled(true)
        gate.release()
        await upload.value
        XCTAssertTrue(sync.historyEnabled)
        XCTAssertFalse(sync.hasSyncedHistory)
        XCTAssertNil(meta.stringArray(forKey: HumSync.uploadedHistoryKey))
    }

    func testLateHistoryDisabledReplyCannotDisableAnotherAccount() async {
        let item = HumHistoryUpload(clientId: "1", text: "dictation", createdAt: 1, appName: nil, wordCount: 1)
        let sync = makeSync(history: [item])
        let gate = HumHeldResponse()
        HumStubProtocol.holdResponse = {
            $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer t" ? gate : nil
        }
        HumStubProtocol.handler = { request, body in
            if request.httpMethod == "PUT" { return (200, body) }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer t" {
                return (403, json(["error": "history_disabled"]))
            }
            return (204, Data())
        }
        let upload = Task { await sync.setHistoryEnabled(true) }
        await fulfillment(of: [gate.started], timeout: 5)
        currentAccount = "bo@example.com"
        sync.bindToAccount()
        store.save(HumDeviceCredential(token: "bo-token", expiresAt: nil))
        await sync.setHistoryEnabled(true)
        gate.release()
        await upload.value
        XCTAssertTrue(sync.historyEnabled)
        XCTAssertTrue(sync.hasSyncedHistory)
        XCTAssertEqual(meta.stringArray(forKey: HumSync.uploadedHistoryKey), ["1"])
    }

    func testRejectedHistoryPayloadBecomesEligibleAfterEditing() async {
        let item = HumHistoryUpload(clientId: "1", text: "long text", createdAt: 1, appName: nil, wordCount: 2)
        let sync = makeSync(history: [item])
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod {
            case "GET": return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true]))
            case "PUT": return (200, body)
            default: return (String(decoding: body, as: UTF8.self).contains("long text") ? 413 : 204, Data())
            }
        }
        await sync.setHistoryEnabled(true)
        XCTAssertNil(meta.stringArray(forKey: HumSync.uploadedHistoryKey))
        XCTAssertFalse(sync.hasSyncedHistory)
        await sync.syncNow()
        XCTAssertEqual(HumStubProtocol.requests.filter { $0.method == "POST" }.count, 1)
        var shorter = item
        shorter.text = "short"
        shorter.wordCount = 1
        let edited = shorter
        sync.historyItems = { [edited] }
        await sync.syncNow()
        XCTAssertEqual(HumStubProtocol.requests.filter { $0.method == "POST" }.count, 2)
        XCTAssertEqual(meta.stringArray(forKey: HumSync.uploadedHistoryKey), ["1"])
    }

    func testRawCheckpointStaysLocalUntilPolishCompletes() {
        var item = HistoryItem(id: UUID(), date: .now, transcript: "raw checkpoint", duration: 1, audioFileURL: nil)
        XCTAssertTrue(HumSync.completedHistory(items: [item], processing: [item.id]).isEmpty)
        item.transcript = "Polished."
        XCTAssertEqual(HumSync.completedHistory(items: [item], processing: []).map(\.text), ["Polished."])
    }

    func testDeleteSyncedHistoryStopsOtherMacsToo() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        let items = [HumHistoryUpload(clientId: "1", text: "hej", createdAt: 1, appName: nil, wordCount: 1)]
        HumStubProtocol.handler = { request, body in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", _): return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true]))
            case ("PUT", _): return (200, body)
            default: return (204, Data())
            }
        }
        let sync = makeSync(history: items)
        await sync.setHistoryEnabled(true)
        XCTAssertTrue(sync.historyEnabled)
        let upload = try XCTUnwrap(HumStubProtocol.requests.first { $0.url.path == "/v1/sync/history" && $0.method == "POST" })
        XCTAssertTrue(String(data: upload.body, encoding: .utf8)!.contains("\"clientId\":\"1\""))

        await sync.deleteSyncedHistory()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertTrue(HumStubProtocol.requests.contains { $0.method == "DELETE" && $0.url.path == "/v1/sync/history" })
        let lastPut = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" })
        XCTAssertEqual(try JSONDecoder().decode(HumSyncDocument.self, from: lastPut.body).historyEnabled, false)
    }

    private func historyJSON(_ on: Bool, at ms: Double) -> Data {
        json(["settings": [:], "dictionary": [:], "historyEnabled": ["value": on, "updatedAt": ms]])
    }

    /// Backend review: the history revision from a pull goes back with a history change.
    func testHistoryRevisionIsSentBack() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.responseHeaders = ["X-Hum-History-Revision": "42"]
        HumStubProtocol.handler = { request, body in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", _): return (200, self.historyJSON(false, at: 1_000))
            case ("PUT", _): return (200, body)
            default: return (204, Data())
            }
        }
        let sync = makeSync()
        await sync.syncNow()
        await sync.setHistoryEnabled(true)
        let put = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" })
        XCTAssertEqual(put.headers["X-Hum-History-Revision"], "42")
        let sent = try JSONDecoder().decode(HumSyncDocument.self, from: put.body)
        XCTAssertEqual(sent.historyEnabled, true)
        XCTAssertEqual(sent.historyUpdatedAt, Date(timeIntervalSince1970: 5_000), "sent as { value, updatedAt } in Unix ms")
        // Sent as a boolean the pushed backend accepts, with its time beside it.
        let raw = try JSONSerialization.jsonObject(with: put.body) as! [String: Any]
        XCTAssertEqual(raw["historyEnabled"] as? Bool, true)
        XCTAssertEqual(raw["historyEnabledUpdatedAt"] as? Double, 5_000_000, "the backend's field name")
    }

    /// Backend review: 409 means pull again. This Mac's change is newer, so send it again
    /// with the fresh revision.
    func testConflictPullsAgainAndRetries() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        var puts = 0
        HumStubProtocol.responseHeaders = ["X-Hum-History-Revision": "7"]
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod ?? "" {
            case "GET":
                return (200, self.historyJSON(false, at: 1_000))
            case "PUT":
                puts += 1
                return puts == 1 ? (409, json(["error": "conflict"])) : (200, body)
            default: return (204, Data())
            }
        }
        let sync = makeSync()
        await sync.setHistoryEnabled(true)
        let sent = HumStubProtocol.requests.filter { $0.method == "PUT" }
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(sent.first?.headers["X-Hum-History-Revision"], "no pull yet this session")
        XCTAssertEqual(sent.last?.headers["X-Hum-History-Revision"], "7")
        XCTAssertTrue(sync.historyEnabled)
        XCTAssertNotEqual(sync.status, .failed)
    }

    /// 409 and the account's switch is newer (history deleted after this Mac's change): it wins.
    func testConflictWithNewerAccountChangeAdoptsIt() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.handler = { request, _ in
            switch request.httpMethod ?? "" {
            case "GET": return (200, self.historyJSON(false, at: 9_000_000))
            case "PUT": return (409, json(["error": "conflict"]))
            default: return (204, Data())
            }
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.setHistoryEnabled(true)
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertEqual(HumStubProtocol.requests.filter { $0.method == "PUT" }.count, 1)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "POST" }, "nothing uploaded")
    }

    /// A settings push that hits 409 also pulls again and retries once.
    func testSyncConflictPullsAgain() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        settings.set("f13", forKey: "selectedHotkey")
        var puts = 0
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod ?? "" {
            case "GET": return (200, json(["settings": [:], "dictionary": [:]]))
            default:
                puts += 1
                return puts == 1 ? (409, json(["error": "conflict"])) : (200, body)
            }
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertEqual(HumStubProtocol.requests.map(\.method), ["GET", "PUT", "GET", "PUT"])
        XCTAssertEqual(sync.status, .synced(Date(timeIntervalSince1970: 5_000)))
    }

    /// Backend review: the history switch has its own time, and the newest change wins both ways.
    func testHistorySwitchNewestWins() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(Date(timeIntervalSince1970: 4_000), forKey: HumSync.historyUpdatedAtKey)
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, self.historyJSON(false, at: 3_000_000)) : (request.httpMethod == "PUT" ? (200, body) : (204, Data()))
        }
        let sync = makeSync()
        await sync.syncNow()
        XCTAssertTrue(sync.historyEnabled, "this Mac turned it on later")
        let put = try XCTUnwrap(HumStubProtocol.requests.last { $0.method == "PUT" })
        XCTAssertEqual(try JSONDecoder().decode(HumSyncDocument.self, from: put.body).historyEnabled, true)

        HumStubProtocol.reset()
        HumStubProtocol.handler = { _, _ in (200, self.historyJSON(false, at: 4_500_000)) }
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled, "another Mac turned it off later")
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "PUT" })
    }

    /// Code review: a deletion on another Mac wins over this Mac's older "on", even when the
    /// account sends no time for it or this Mac's clock is ahead.
    func testDeletionElsewhereWinsOverThisMacsOn() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(Date(timeIntervalSince1970: 4_000), forKey: HumSync.historyUpdatedAtKey)
        meta.set("100", forKey: HumSync.historyRevisionKey)
        HumStubProtocol.responseHeaders = ["X-Hum-History-Revision": "200"]
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, json(["settings": [:], "dictionary": [:], "historyEnabled": false])) : (200, body)
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "PUT" }, "no 'on' sent back")
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "POST" }, "nothing uploaded")
    }

    /// Code review, backend as pushed: the account's off with a newer `historyEnabledUpdatedAt`
    /// (a deletion) wins over this Mac's older on, with no revision header at all.
    func testDeletionTimeFromTheBackendWins() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(Date(timeIntervalSince1970: 4_000), forKey: HumSync.historyUpdatedAtKey)
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET"
                ? (200, json(["settings": [:], "dictionary": [:], "historyEnabled": false, "historyEnabledUpdatedAt": 4_500_000]))
                : (200, body)
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "POST" })
    }

    /// Code review: turning history back on cancels a delete that hadn't gone through.
    func testTurningHistoryOnCancelsAPendingDelete() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod ?? "" {
            case "DELETE": return (503, json(["error": "offline"]))
            case "GET": return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": true, "historyEnabledUpdatedAt": 5_000_000]))
            case "PUT": return (200, body)
            default: return (204, Data())
            }
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.deleteSyncedHistory()
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com"])
        await sync.setHistoryEnabled(true)
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), [])
        let deletesBefore = HumStubProtocol.requests.filter { $0.method == "DELETE" }.count
        await sync.syncNow()
        XCTAssertEqual(HumStubProtocol.requests.filter { $0.method == "DELETE" }.count, deletesBefore, "no stale delete")
        XCTAssertTrue(sync.historyEnabled)
    }

    /// Security review: a pending delete is kept for its account through sign-out.
    func testPendingDeleteSurvivesSignOutForItsAccount() async {
        meta.set("anna@example.com", forKey: HumSync.deletePendingKey)
        let sync = makeSync()
        currentAccount = nil
        sync.accountChanged()
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), ["anna@example.com"])
        XCTAssertNil(meta.string(forKey: HumSync.deletePendingKey), "migrated the old single-account marker")
        XCTAssertFalse(sync.hasSyncedHistory)

        // Back in as the same account: the button is there again, and the delete runs on the
        // first sync, even before the first-sync question.
        currentAccount = "anna@example.com"
        sync.bindToAccount()
        XCTAssertTrue(sync.hasSyncedHistory)
        HumStubProtocol.handler = { request, _ in
            request.httpMethod == "GET" ? (200, self.remoteJSON(hotkey: "fn", at: 1_000)) : (204, Data())
        }
        await sync.syncNow()
        XCTAssertEqual(sync.status, .needsFirstChoice)
        XCTAssertTrue(HumStubProtocol.requests.contains { $0.method == "DELETE" })
        XCTAssertEqual(meta.stringArray(forKey: HumSync.pendingDeletesKey), [])
        XCTAssertFalse(sync.hasSyncedHistory)
    }

    /// Code review (privacy): another Mac turning history on never starts uploading here.
    func testAnotherMacTurningHistoryOnDoesNotUploadHere() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.handler = { request, body in
            request.httpMethod == "GET" ? (200, self.historyJSON(true, at: 4_000_000)) : (200, body)
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.method == "POST" })
    }

    /// PR review: a delete that fails is retried, and its button stays until it goes through.
    func testFailedDeleteIsRetriedAndKeepsTheButton() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        HumStubProtocol.handler = { request, body in
            switch request.httpMethod ?? "" {
            case "DELETE": return (503, json(["error": "offline"]))
            case "PUT": return (200, body)
            case "GET": return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": false]))
            default: return (204, Data())
            }
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.setHistoryEnabled(true)
        XCTAssertTrue(sync.hasSyncedHistory)
        await sync.deleteSyncedHistory()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertTrue(sync.hasSyncedHistory, "the delete button stays")

        HumStubProtocol.handler = { request, body in
            switch request.httpMethod ?? "" {
            case "GET": return (200, json(["settings": [:], "dictionary": [:], "historyEnabled": false]))
            case "PUT": return (200, body)
            default: return (204, Data())
            }
        }
        await sync.syncNow()
        XCTAssertTrue(HumStubProtocol.requests.filter { $0.method == "DELETE" }.count >= 2)
        XCTAssertFalse(sync.hasSyncedHistory)
    }

    /// Backend review: 403 `history_disabled` stops uploading and turns it off here.
    func testHistoryDisabledStopsUploading() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(Date(timeIntervalSince1970: 4_000), forKey: HumSync.historyUpdatedAtKey)
        HumStubProtocol.handler = { request, _ in
            switch request.httpMethod ?? "" {
            case "GET": return (200, self.historyJSON(true, at: 4_000_000))
            default: return (403, json(["error": "history_disabled"]))
            }
        }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertNil(meta.stringArray(forKey: HumSync.uploadedHistoryKey))
        XCTAssertNotEqual(sync.status, .failed)
    }

    /// Backend review: 413 on a history batch sends it in halves; one entry that is still too
    /// large is skipped instead of blocking the rest.
    func testTooLargeHistoryIsSplit() async throws {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        meta.set(Date(timeIntervalSince1970: 4_000), forKey: HumSync.historyUpdatedAtKey)
        let items = (1...3).map { HumHistoryUpload(clientId: "\($0)", text: $0 == 3 ? "huge" : "ok", createdAt: 1, appName: nil, wordCount: 1) }
        HumStubProtocol.handler = { request, body in
            if request.httpMethod == "GET" { return (200, self.historyJSON(true, at: 4_000_000)) }
            let sent = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["items"] as? [[String: Any]] ?? []
            return sent.count > 1 || sent.contains { $0["text"] as? String == "huge" } ? (413, json(["error": "too_large"])) : (204, Data())
        }
        let sync = makeSync(history: items)
        await sync.syncNow()
        XCTAssertEqual(Set(meta.stringArray(forKey: HumSync.uploadedHistoryKey) ?? []), ["1", "2"])
        let first = try XCTUnwrap(HumStubProtocol.requests.first { $0.method == "POST" })
        XCTAssertTrue(String(data: first.body, encoding: .utf8)!.contains("\"appName\":\"\""), "the server needs appName as a string")
        XCTAssertNotEqual(sync.status, .failed)
    }

    /// `GET /v1/sync/history` pages.
    func testHistoryPagesFromTheAccount() async throws {
        HumStubProtocol.handler = { request, _ in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
            return cursor == nil
                ? (200, json(["items": [["clientId": "1", "text": "hej", "createdAt": 1, "appName": "Notes", "wordCount": 1]], "cursor": "a+b"]))
                : (200, json(["items": [], "cursor": NSNull()]))
        }
        let api = HumAPI(session: HumStubProtocol.session, baseURL: devBase)
        let first = try await api.history(token: "t")
        XCTAssertEqual(first.items.first?.appName, "Notes")
        XCTAssertEqual(first.cursor, "a+b")
        let last = try await api.history(token: "t", cursor: first.cursor)
        XCTAssertNil(last.cursor)
        XCTAssertEqual(HumStubProtocol.requests.last?.url.path, "/v1/sync/history")
        let sentCursor = URLComponents(url: HumStubProtocol.requests.last!.url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        XCTAssertEqual(sentCursor, "a+b")
    }

    func testAnotherMacTurningHistoryOffTurnsItOffHere() async {
        meta.set(true, forKey: HumSync.firstChoiceKey)
        meta.set(true, forKey: HumSync.historyEnabledKey)
        HumStubProtocol.handler = { _, _ in (200, json(["settings": [:], "dictionary": [:], "historyEnabled": false])) }
        let sync = makeSync(history: [HumHistoryUpload(clientId: "1", text: "x", createdAt: 1, appName: nil, wordCount: 1)])
        XCTAssertTrue(sync.historyEnabled)
        await sync.syncNow()
        XCTAssertFalse(sync.historyEnabled)
        XCTAssertFalse(HumStubProtocol.requests.contains { $0.url.path == "/v1/sync/history" }, "no re-upload")
    }

    /// Code re-review: in the app, sync's bookkeeping shares preferences with the synced
    /// settings. Writing it must not schedule another sync (that looped every 2 seconds).
    func testBookkeepingWritesDoNotStartAnotherSync() async throws {
        let shared = settings!
        HumStubProtocol.handler = { _, _ in (200, json(["settings": [:], "dictionary": [:]])) }
        let sync = HumSync(
            makeAPI: { HumAPI(session: HumStubProtocol.session, baseURL: devBase) }, tokenStore: store,
            settings: shared, meta: shared, isEligible: { true }, historyItems: { [] },
            accountID: { "anna@example.com" }, now: { Date(timeIntervalSince1970: 5_000) })
        await sync.syncNow()
        sync.start()
        try await Task.sleep(for: .milliseconds(300))  // the launch sync from start()
        shared.set(Data([1]), forKey: HumSync.documentKey)
        shared.set("anna@example.com", forKey: HumSync.accountKey)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(sync.hasScheduledPush, "bookkeeping is not a settings change")

        shared.set("f13", forKey: "selectedHotkey")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(sync.hasScheduledPush, "a real edit schedules a push")
    }

    func testNotEligibleDoesNothing() async {
        let sync = HumSync(
            makeAPI: { HumAPI(session: HumStubProtocol.session, baseURL: devBase) }, tokenStore: store,
            settings: settings, meta: meta, isEligible: { false })
        await sync.syncNow()
        XCTAssertEqual(sync.status, .off)
        XCTAssertTrue(HumStubProtocol.requests.isEmpty)
    }
}
