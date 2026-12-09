import AVFoundation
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
    nonisolated(unsafe) static var recorded: [Recorded] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock(); recorded = []; handler = nil; lock.unlock()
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
        Self.lock.unlock()
        let (status, data) = handler?(request, body) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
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

private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private struct StubAuthenticator: HumWebAuthenticating {
    var result: (URL) throws -> URL
    func authenticate(url: URL, callbackScheme: String) async throws -> URL { try result(url) }
}

private let devBase = URL(string: "https://dev-deployment.hum.invalid")!

private func meJSON(
    plan: String = "pro", used: Double = 600, limit: Double = 54_000, notice: String? = nil,
    rotated: String? = nil
) -> Data {
    var body: [String: Any] = [
        "email": "anna@example.com", "signInMethod": "apple", "plan": plan, "interval": "month",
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
        do {
            _ = try await RemoteCleanupClient.cleanup(provider: .humCloud, modelID: "x", transcript: "hello")
            XCTFail("expected quota error")
        } catch RemoteCleanupClient.CleanupError.humCloud(let error) {
            XCTAssertEqual(error, .quotaReached)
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

    private func makeSync(history: [HumHistoryUpload] = []) -> HumSync {
        let session = HumStubProtocol.session
        return HumSync(
            makeAPI: { HumAPI(session: session, baseURL: devBase) }, tokenStore: store,
            settings: settings, meta: meta, isEligible: { [unowned self] in currentAccount != nil },
            historyItems: { history }, accountID: { [unowned self] in currentAccount },
            now: { Date(timeIntervalSince1970: 5_000) })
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
