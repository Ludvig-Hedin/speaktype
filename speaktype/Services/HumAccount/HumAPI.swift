import Foundation

// MARK: - Account profile (`GET /v1/me`)

nonisolated struct HumAccountProfile: Codable, Equatable {
    enum Plan: String, Codable { case free, trial, pro, grace }
    enum Interval: String, Codable { case month, year }
    enum Notice: String, Codable {
        case quotaReached = "quota_reached"
        case trialOver = "trial_over"
        case paymentFailed = "payment_failed"
        case proEnded = "pro_ended"
    }

    struct Usage: Codable, Equatable {
        var usedSeconds: Double
        var limitSeconds: Double
        var resetsAt: Date?
    }

    var email: String
    var signInMethod: String?
    var plan: Plan
    var interval: Interval?
    var periodEnd: Date?
    var trialEndsAt: Date?
    var usage: Usage
    var notice: Notice?
    var syncEnabled: Bool

    /// The plan lets this Mac use Hum Cloud at all (hours may still be used up).
    var hasCloudPlan: Bool { plan != .free }

    var quotaUsedUp: Bool {
        notice == .quotaReached || (usage.limitSeconds > 0 && usage.usedSeconds >= usage.limitSeconds)
    }

    /// Hum Cloud can take a dictation right now.
    var canUseCloud: Bool { hasCloudPlan && !quotaUsedUp }

    /// Pro features beyond dictation (sync) follow the paid or trial plan.
    var hasPro: Bool { plan == .pro || plan == .trial || plan == .grace }

    enum CodingKeys: String, CodingKey {
        case email, signInMethod, plan, interval, periodEnd, trialEndsAt, usage, notice, syncEnabled
    }

    init(
        email: String, signInMethod: String?, plan: Plan, interval: Interval?, periodEnd: Date?,
        trialEndsAt: Date?, usage: Usage, notice: Notice?, syncEnabled: Bool
    ) {
        self.email = email
        self.signInMethod = signInMethod
        self.plan = plan
        self.interval = interval
        self.periodEnd = periodEnd
        self.trialEndsAt = trialEndsAt
        self.usage = usage
        self.notice = notice
        self.syncEnabled = syncEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decode(String.self, forKey: .email)
        signInMethod = try c.decodeIfPresent(String.self, forKey: .signInMethod)
        plan = (try? c.decode(Plan.self, forKey: .plan)) ?? .free
        interval = try? c.decodeIfPresent(Interval.self, forKey: .interval)
        periodEnd = try c.decodeFlexibleDate(.periodEnd)
        trialEndsAt = try c.decodeFlexibleDate(.trialEndsAt)
        usage = try c.decodeIfPresent(Usage.self, forKey: .usage) ?? Usage(usedSeconds: 0, limitSeconds: 0, resetsAt: nil)
        // An unknown notice from a newer server is ignored rather than failing the whole profile.
        notice = try? c.decodeIfPresent(Notice.self, forKey: .notice)
        syncEnabled = try c.decodeIfPresent(Bool.self, forKey: .syncEnabled) ?? false
    }
}

extension HumAccountProfile {
    /// The cached profile uses the wire format (dates as Unix milliseconds), so the decoder
    /// that reads `/v1/me` reads the cache back unchanged.
    static var cacheEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode((date.timeIntervalSince1970 * 1000).rounded())
        }
        return encoder
    }

    static var cacheDecoder: JSONDecoder { JSONDecoder() }
}

extension HumAccountProfile.Usage {
    enum CodingKeys: String, CodingKey { case usedSeconds, limitSeconds, resetsAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usedSeconds = try c.decodeIfPresent(Double.self, forKey: .usedSeconds) ?? 0
        limitSeconds = try c.decodeIfPresent(Double.self, forKey: .limitSeconds) ?? 0
        resetsAt = try c.decodeFlexibleDate(.resetsAt)
    }
}

nonisolated extension KeyedDecodingContainer {
    /// Every timestamp on the wire is Unix milliseconds (contract); ISO 8601 is accepted too.
    func decodeFlexibleDate(_ key: Key) throws -> Date? {
        if let number = try? decodeIfPresent(Double.self, forKey: key) {
            return Date(timeIntervalSince1970: number / 1000)
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: text) { return date }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: text)
        }
        return nil
    }
}

// MARK: - Errors

/// Every failure the Hum backend can report, from `{ "error": "<code>", "message": "..." }`.
nonisolated enum HumAPIError: Error, Equatable, LocalizedError {
    case invalidToken
    case quotaReached
    case trialOver
    case noEntitlement
    case invalidCode
    case server(status: Int, code: String?)
    case network(transient: Bool)
    case badResponse
    /// This Mac couldn't read its own token (Keychain hiccup). Not a sign-out.
    case noLocalToken
    /// 429 `busy`: too many requests, try again shortly.
    case busy(retryAfter: Double?)
    /// 409 `conflict`: the account changed underneath (history deleted elsewhere). Re-pull.
    case conflict
    /// 413 `too_large`.
    case tooLarge
    /// 502 `upstream`: the speech service failed this request.
    case upstream
    /// 503 `offline`: Hum Cloud is temporarily unavailable.
    case offline
    /// 503 `trial_paused`: new trials are paused for everyone. Not the same as trial over.
    case trialPaused
    /// 403 `history_disabled`: the account has history sync off.
    case historyDisabled
    /// 404 `no_subscription`: nothing to manage yet.
    case noSubscription

    /// The server refused Hum Cloud for this account: switch to the Mac's model.
    var isEntitlementRefusal: Bool {
        switch self {
        case .quotaReached, .trialOver, .noEntitlement, .trialPaused: return true
        default: return false
        }
    }

    /// Hum Cloud is there but couldn't take this request right now: use the Mac's model,
    /// keep the recording, and try Hum Cloud again next time.
    var isTemporaryOutage: Bool {
        switch self {
        case .upstream, .offline, .busy, .network: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidToken: return "Signed out of Hum."
        case .quotaReached: return "Hum Cloud hours used up."
        case .trialOver: return "Hum Cloud trial over."
        case .noEntitlement: return "Hum Cloud needs Pro."
        case .invalidCode: return "Sign-in link expired."
        case .server(let status, _): return "Hum Cloud error (HTTP \(status))."
        case .network: return "Can't reach Hum Cloud."
        case .badResponse: return "Unexpected reply from Hum Cloud."
        case .noLocalToken: return "Couldn't read the Hum sign-in on this Mac."
        case .busy: return "Hum Cloud is busy."
        case .conflict: return "Hum Cloud changed. Syncing again."
        case .tooLarge: return "Too large for Hum Cloud."
        case .upstream: return "Hum Cloud couldn't finish this one."
        case .offline: return "Hum Cloud is unavailable for now."
        case .trialPaused: return "Hum Cloud trials are paused for now."
        case .historyDisabled: return "History sync is off."
        case .noSubscription: return "No subscription to manage."
        }
    }

    static func from(status: Int, body: Data, retryAfter: String? = nil) -> HumAPIError {
        let code = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
        switch (status, code) {
        case (401, _): return .invalidToken
        case (402, "trial_over"): return .trialOver
        case (402, _): return .quotaReached
        case (403, "history_disabled"): return .historyDisabled
        case (403, _): return .noEntitlement
        case (404, "no_subscription"): return .noSubscription
        case (409, _): return .conflict
        case (413, _): return .tooLarge
        case (429, _):
            let seconds = retryAfter.flatMap(Double.init)
            return .busy(retryAfter: seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
        case (502, _): return .upstream
        case (503, "trial_paused"): return .trialPaused
        case (503, _): return .offline
        case (400, "invalid_code"): return .invalidCode
        default: return .server(status: status, code: code)
        }
    }

    /// Statuses Hum Cloud answers with its own error codes; the relay clients hand these to
    /// `from(status:body:)` instead of treating them like any provider's HTTP error.
    static let humCloudStatuses: Set<Int> = [401, 402, 403, 404, 409, 413, 429, 502, 503]

    static func from(urlError: Error) -> HumAPIError {
        let transientCodes: [URLError.Code] = [
            .notConnectedToInternet, .networkConnectionLost, .timedOut,
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        ]
        let code = (urlError as? URLError)?.code
        return .network(transient: code.map(transientCodes.contains) ?? false)
    }
}

// MARK: - Sync payloads (`/v1/sync`)

/// A synced setting value. Settings are strings or switches today.
nonisolated indirect enum HumSyncValue: Codable, Equatable {
    case string(String)
    case bool(Bool)
    case number(Double)
    /// A flat object, for example a custom hotkey with its key code and modifiers.
    case object([String: HumSyncValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        self = .object(try c.decode([String: HumSyncValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded(), abs(n) < 9_007_199_254_740_991 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .object(let o): try c.encode(o)
        }
    }
}

nonisolated struct HumSyncSetting: Codable, Equatable {
    var value: HumSyncValue
    var updatedAt: Date

    enum CodingKeys: String, CodingKey { case value, updatedAt }
    init(value: HumSyncValue, updatedAt: Date) { self.value = value; self.updatedAt = updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try c.decode(HumSyncValue.self, forKey: .value)
        updatedAt = try c.decodeFlexibleDate(.updatedAt) ?? .distantPast
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode((updatedAt.timeIntervalSince1970 * 1000).rounded(), forKey: .updatedAt)
    }
}

nonisolated struct HumSyncWord: Codable, Equatable {
    var deleted: Bool
    var updatedAt: Date

    enum CodingKeys: String, CodingKey { case deleted, updatedAt }
    init(deleted: Bool, updatedAt: Date) { self.deleted = deleted; self.updatedAt = updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        updatedAt = try c.decodeFlexibleDate(.updatedAt) ?? .distantPast
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deleted, forKey: .deleted)
        try c.encode((updatedAt.timeIntervalSince1970 * 1000).rounded(), forKey: .updatedAt)
    }
}

nonisolated struct HumSyncDocument: Codable, Equatable {
    var settings: [String: HumSyncSetting] = [:]
    var dictionary: [String: HumSyncWord] = [:]
    /// History sync on or off for the account, with when it last changed. Newest wins.
    var historyEnabled: Bool?
    /// Wire name `historyEnabledUpdatedAt` (Unix ms).
    var historyUpdatedAt: Date?
    /// `X-Hum-History-Revision` from the last pull; sent back with a change so the server can
    /// refuse a stale "history on" after a deletion (409). Not part of the body.
    var historyRevision: String?

    var isEmpty: Bool { settings.isEmpty && dictionary.isEmpty }

    init(settings: [String: HumSyncSetting] = [:], dictionary: [String: HumSyncWord] = [:],
         historyEnabled: Bool? = nil, historyUpdatedAt: Date? = nil) {
        self.settings = settings
        self.dictionary = dictionary
        self.historyEnabled = historyEnabled
        self.historyUpdatedAt = historyUpdatedAt
    }

    enum CodingKeys: String, CodingKey {
        case settings, dictionary, historyEnabled
        case historyUpdatedAt = "historyEnabledUpdatedAt"
        case legacyHistoryUpdatedAt = "historyUpdatedAt"
    }
    private struct HistoryEntry: Codable { var value: Bool; var updatedAt: Double? }

    /// Wire shape: `historyEnabled: Bool` plus `historyEnabledUpdatedAt` (Unix ms) beside it.
    /// `historyEnabled: { value, updatedAt }` and `historyUpdatedAt` are read too.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decodeIfPresent([String: HumSyncSetting].self, forKey: .settings) ?? [:]
        dictionary = try c.decodeIfPresent([String: HumSyncWord].self, forKey: .dictionary) ?? [:]
        if let entry = try? c.decodeIfPresent(HistoryEntry.self, forKey: .historyEnabled) {
            historyEnabled = entry.value
            historyUpdatedAt = entry.updatedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        } else {
            historyEnabled = try? c.decodeIfPresent(Bool.self, forKey: .historyEnabled)
            historyUpdatedAt = try c.decodeFlexibleDate(.historyUpdatedAt) ?? c.decodeFlexibleDate(.legacyHistoryUpdatedAt)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)
        try c.encode(dictionary, forKey: .dictionary)
        if let historyEnabled {
            try c.encode(historyEnabled, forKey: .historyEnabled)
            if let historyUpdatedAt {
                try c.encode((historyUpdatedAt.timeIntervalSince1970 * 1000).rounded(), forKey: .historyUpdatedAt)
            }
        }
    }
}

nonisolated struct HumHistoryPage: Decodable, Equatable {
    var items: [HumHistoryUpload]
    var cursor: String?
}

nonisolated struct HumHistoryUpload: Codable, Hashable {
    var clientId: String
    var text: String
    var createdAt: Double
    /// Always sent as a string (empty when unknown): the server requires one.
    var appName: String
    var wordCount: Int

    init(clientId: String, text: String, createdAt: Double, appName: String?, wordCount: Int) {
        self.clientId = clientId
        self.text = text
        self.createdAt = createdAt
        self.appName = appName ?? ""
        self.wordCount = wordCount
    }

    enum CodingKeys: String, CodingKey { case clientId, text, createdAt, appName, wordCount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decode(String.self, forKey: .clientId)
        text = try c.decode(String.self, forKey: .text)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? ""
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount) ?? 0
    }
}

// MARK: - Client

/// The Mac app's side of the Hum Pro API contract (plan section 9). Every call except
/// `redeem` sends the device token. All work is off the main actor.
nonisolated struct HumAPI {
    var session: URLSession
    var baseURL: URL
    /// Waits before retrying a 429 `busy` reply (a `Retry-After` up to 5 s wins).
    var busyRetryDelays: [Double] = [0.5, 1.5]

    static var live: HumAPI { HumAPI(session: HumNetwork.session, baseURL: HumBackend.apiBase) }

    private func url(_ path: String) -> URL {
        baseURL.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    func request(_ method: String, _ path: String, token: String?, json: Any? = nil) throws -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    /// Sends, retrying a 429 `busy` reply with a short backoff (it was not processed).
    func send(_ request: URLRequest) async throws -> Data {
        try await sendReturningResponse(request).data
    }

    func sendReturningResponse(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 0
        while true {
            do {
                return try await sendOnce(request)
            } catch HumAPIError.busy(let retryAfter) where attempt < busyRetryDelays.count {
                let wait = min(retryAfter ?? busyRetryDelays[attempt], 5)
                try await Task.sleep(for: .milliseconds(Int(wait * 1000)))
                attempt += 1
            }
        }
    }

    private func sendOnce(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw HumAPIError.from(urlError: error)
        }
        guard let http = response as? HTTPURLResponse else { throw HumAPIError.badResponse }
        guard (200...299).contains(http.statusCode) else {
            throw HumAPIError.from(
                status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        return (data, http)
    }

    private func decoder() -> JSONDecoder { JSONDecoder() }

    // MARK: Devices

    func redeem(code: String, verifier: String, deviceName: String, macHash: String) async throws -> HumDeviceCredential {
        let body = ["code": code, "verifier": verifier, "deviceName": deviceName, "macHash": macHash]
        let data = try await send(try request("POST", "/v1/devices/redeem", token: nil, json: body))
        struct Response: Decodable {
            let token: String
            let expiresAt: Date?
            enum CodingKeys: String, CodingKey { case token, expiresAt }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                token = try c.decode(String.self, forKey: .token)
                expiresAt = try c.decodeFlexibleDate(.expiresAt)
            }
        }
        guard let response = try? decoder().decode(Response.self, from: data), !response.token.isEmpty else {
            throw HumAPIError.badResponse
        }
        return HumDeviceCredential(token: response.token, expiresAt: response.expiresAt)
    }

    func signOut(token: String) async throws {
        _ = try await send(try request("POST", "/v1/devices/signout", token: token))
    }

    // MARK: Me

    struct Me: Equatable {
        var profile: HumAccountProfile
        var rotatedToken: HumDeviceCredential?
    }

    func me(token: String) async throws -> Me {
        let data = try await send(try request("GET", "/v1/me", token: token))
        guard let profile = try? decoder().decode(HumAccountProfile.self, from: data) else {
            throw HumAPIError.badResponse
        }
        var rotated: HumDeviceCredential?
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let token = json["rotatedToken"] as? String, !token.isEmpty {
                rotated = HumDeviceCredential(token: token, expiresAt: nil)
            } else if let object = json["rotatedToken"] as? [String: Any], let token = object["token"] as? String {
                let expires = (object["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
                rotated = HumDeviceCredential(token: token, expiresAt: expires)
            }
        }
        return Me(profile: profile, rotatedToken: rotated)
    }

    // MARK: Billing

    func checkoutURL(token: String, interval: HumAccountProfile.Interval) async throws -> URL {
        try await urlResponse(try request("POST", "/v1/checkout", token: token, json: ["interval": interval.rawValue]))
    }

    func portalURL(token: String) async throws -> URL {
        try await urlResponse(try request("POST", "/v1/portal", token: token))
    }

    private func urlResponse(_ request: URLRequest) async throws -> URL {
        let data = try await send(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["url"] as? String, let url = URL(string: text), url.scheme == "https" else {
            throw HumAPIError.badResponse
        }
        return url
    }

    // MARK: Sync

    static let historyRevisionHeader = "X-Hum-History-Revision"

    func getSync(token: String) async throws -> HumSyncDocument {
        try decodeSync(try await sendReturningResponse(try request("GET", "/v1/sync", token: token)))
    }

    /// `changes.historyRevision` (from the last pull) goes back as a header.
    func putSync(token: String, changes: HumSyncDocument) async throws -> HumSyncDocument {
        var request = try request("PUT", "/v1/sync", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let revision = changes.historyRevision { request.setValue(revision, forHTTPHeaderField: Self.historyRevisionHeader) }
        request.httpBody = try JSONEncoder().encode(changes)
        return try decodeSync(try await sendReturningResponse(request))
    }

    private func decodeSync(_ reply: (data: Data, response: HTTPURLResponse)) throws -> HumSyncDocument {
        guard var doc = try? decoder().decode(HumSyncDocument.self, from: reply.data) else { throw HumAPIError.badResponse }
        doc.historyRevision = reply.response.value(forHTTPHeaderField: Self.historyRevisionHeader)
        return doc
    }

    /// One page of the account's synced history, newest first. A nil cursor is the last page.
    func history(token: String, cursor: String? = nil) async throws -> HumHistoryPage {
        var request = try request("GET", "/v1/sync/history", token: token)
        if let cursor, let base = request.url, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "cursor", value: cursor)]
            request.url = components.url
        }
        let data = try await send(request)
        guard let page = try? decoder().decode(HumHistoryPage.self, from: data) else { throw HumAPIError.badResponse }
        return page
    }

    func uploadHistory(token: String, items: [HumHistoryUpload]) async throws {
        var request = try request("POST", "/v1/sync/history", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["items": items])
        _ = try await send(request)
    }

    func meetings(token: String, cursor: String? = nil) async throws -> HumMeetingPage {
        var request = try request("GET", "/v1/sync/meetings", token: token)
        if let cursor, let base = request.url, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "cursor", value: cursor)]
            request.url = components.url
        }
        let data = try await send(request)
        guard let page = try? decoder().decode(HumMeetingPage.self, from: data) else { throw HumAPIError.badResponse }
        return page
    }

    func uploadMeetings(token: String, items: [HumMeetingNote]) async throws {
        var request = try request("PUT", "/v1/sync/meetings", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["items": items])
        _ = try await send(request)
    }

    func deleteHistory(token: String) async throws {
        _ = try await send(try request("DELETE", "/v1/sync/history", token: token))
    }
}

/// One URL session for every Hum Cloud call, replaceable in tests with a stubbed one.
nonisolated enum HumNetwork {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static var session: URLSession {
        get { lock.lock(); defer { lock.unlock() }; return _session }
        set { lock.lock(); _session = newValue; lock.unlock() }
    }
}
