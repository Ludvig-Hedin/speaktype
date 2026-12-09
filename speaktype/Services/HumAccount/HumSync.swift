import AppKit
import Combine
import Foundation

// MARK: - Engine (pure, testable)

/// Sync rules (plan section 11): an allowlist of settings plus the personal dictionary, each
/// entry with its own timestamp so the newest change to that entry wins. Removed words keep a
/// deletion marker so they stay removed. Never keys, consent, microphone or model choices.
nonisolated enum HumSyncEngine {
    enum Kind { case string, bool }

    struct Field {
        let remoteKey: String
        let localKey: String
        let kind: Kind
    }

    static let allowlist: [Field] = [
        Field(remoteKey: "hotkey", localKey: "selectedHotkey", kind: .string),
        Field(remoteKey: "spokenLanguage", localKey: DictationHints.languageKey, kind: .string),
        Field(remoteKey: "polishEnabled", localKey: WritingPolishUserDefaults.enabledKey, kind: .bool),
        Field(remoteKey: "polishStyle", localKey: WritingPolishUserDefaults.presetKey, kind: .string),
        Field(remoteKey: "removeFillerWords", localKey: WritingPolishUserDefaults.removeFillersKey, kind: .bool),
    ]

    static var localKeys: Set<String> { Set(allowlist.map(\.localKey) + [DictationHints.dictionaryKey]) }

    /// Current values of the allowlisted settings. Unset settings are left out.
    static func readValues(_ defaults: UserDefaults) -> [String: HumSyncValue] {
        var values: [String: HumSyncValue] = [:]
        for field in allowlist {
            guard let raw = defaults.object(forKey: field.localKey) else { continue }
            switch field.kind {
            case .string:
                if let s = raw as? String { values[field.remoteKey] = .string(s) }
            case .bool:
                if let b = raw as? Bool { values[field.remoteKey] = .bool(b) }
            }
        }
        return values
    }

    static func writeValue(_ value: HumSyncValue, remoteKey: String, to defaults: UserDefaults) {
        guard let field = allowlist.first(where: { $0.remoteKey == remoteKey }) else { return }
        switch (field.kind, value) {
        case (.string, .string(let s)): defaults.set(s, forKey: field.localKey)
        case (.bool, .bool(let b)): defaults.set(b, forKey: field.localKey)
        default: break  // A value of the wrong type from another version is ignored.
        }
    }

    /// Dictionary words in the order the user typed them, without blanks or repeats.
    static func words(in text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let word = line.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            out.append(word)
        }
        return out
    }

    /// Stamps every local edit since `known` with `now`. Returns the updated document and
    /// whether anything changed.
    static func stampLocalChanges(
        known: HumSyncDocument, values: [String: HumSyncValue], dictionaryText: String, now: Date
    ) -> (HumSyncDocument, Bool) {
        var doc = known
        var changed = false
        for (key, value) in values where doc.settings[key]?.value != value {
            doc.settings[key] = HumSyncSetting(value: value, updatedAt: now)
            changed = true
        }
        let current = words(in: dictionaryText)
        let currentSet = Set(current.map { $0.lowercased() })
        for word in current {
            let existing = doc.dictionary.first { $0.key.lowercased() == word.lowercased() }
            if existing == nil || existing?.value.deleted == true {
                if let existing, existing.key != word { doc.dictionary.removeValue(forKey: existing.key) }
                doc.dictionary[word] = HumSyncWord(deleted: false, updatedAt: now)
                changed = true
            }
        }
        for (word, entry) in doc.dictionary where !entry.deleted && !currentSet.contains(word.lowercased()) {
            doc.dictionary[word] = HumSyncWord(deleted: true, updatedAt: now)
            changed = true
        }
        return (doc, changed)
    }

    /// Per entry, the newest `updatedAt` wins. On a tie the account's copy wins, so every Mac
    /// ends up with the same answer.
    static func merge(local: HumSyncDocument, remote: HumSyncDocument) -> HumSyncDocument {
        var out = HumSyncDocument()
        for key in Set(local.settings.keys).union(remote.settings.keys) {
            switch (local.settings[key], remote.settings[key]) {
            case let (l?, r?): out.settings[key] = l.updatedAt > r.updatedAt ? l : r
            case let (l?, nil): out.settings[key] = l
            case let (nil, r?): out.settings[key] = r
            default: break
            }
        }
        for word in Set(local.dictionary.keys).union(remote.dictionary.keys) {
            switch (local.dictionary[word], remote.dictionary[word]) {
            case let (l?, r?): out.dictionary[word] = l.updatedAt > r.updatedAt ? l : r
            case let (l?, nil): out.dictionary[word] = l
            case let (nil, r?): out.dictionary[word] = r
            default: break
            }
        }
        out.historyEnabled = remote.historyEnabled ?? local.historyEnabled
        return out
    }

    /// Entries the account doesn't have yet, or has an older copy of.
    static func outgoing(local: HumSyncDocument, remote: HumSyncDocument) -> HumSyncDocument {
        var out = HumSyncDocument()
        for (key, entry) in local.settings where (remote.settings[key]?.updatedAt ?? .distantPast) < entry.updatedAt {
            out.settings[key] = entry
        }
        for (word, entry) in local.dictionary where (remote.dictionary[word]?.updatedAt ?? .distantPast) < entry.updatedAt {
            out.dictionary[word] = entry
        }
        return out
    }

    /// The dictionary text after a merge: words the user already had keep their order, words
    /// from other Macs are added at the end, deleted words are removed.
    static func dictionaryText(current: String, merged: HumSyncDocument) -> String {
        let alive = merged.dictionary.filter { !$0.value.deleted }
        let aliveLower = Set(alive.keys.map { $0.lowercased() })
        var result = words(in: current).filter { aliveLower.contains($0.lowercased()) }
        let present = Set(result.map { $0.lowercased() })
        let added = alive.keys
            .filter { !present.contains($0.lowercased()) }
            .sorted { (alive[$0]!.updatedAt, $0) < (alive[$1]!.updatedAt, $1) }
        result += added
        return result.joined(separator: "\n")
    }

    /// "Keep this Mac's": every local entry becomes the newest, and words only the account
    /// has are marked deleted.
    static func keepThisMac(local: HumSyncDocument, remote: HumSyncDocument, now: Date) -> HumSyncDocument {
        var doc = local
        for key in doc.settings.keys { doc.settings[key]?.updatedAt = now }
        for word in doc.dictionary.keys { doc.dictionary[word]?.updatedAt = now }
        for (word, entry) in remote.dictionary where !entry.deleted && doc.dictionary[word] == nil {
            doc.dictionary[word] = HumSyncWord(deleted: true, updatedAt: now)
        }
        return doc
    }
}

// MARK: - Service

/// Keeps the allowlisted settings and the dictionary in step across a Pro user's Macs.
/// Pull on launch, on wake and every 5 minutes; push 2 seconds after a local change.
@MainActor
final class HumSync: ObservableObject {
    static let shared = HumSync()

    enum Status: Equatable {
        case off
        case idle
        case syncing
        /// First sync on this Mac and the account already has settings: ask once.
        case needsFirstChoice
        case synced(Date)
        case failed
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var historyEnabled: Bool
    @Published private(set) var isDeletingHistory = false

    var makeAPI: () -> HumAPI
    let tokenStore: HumDeviceTokenStore
    /// Where the synced settings live (the app's own preferences).
    let settings: UserDefaults
    /// Sync bookkeeping: timestamps, first-sync choice, uploaded history ids.
    let meta: UserDefaults
    var isEligible: @MainActor () -> Bool
    var historyItems: @MainActor () -> [HumHistoryUpload]
    /// Which account the stored sync state belongs to (nil when signed out).
    var accountID: @MainActor () -> String?
    var now: () -> Date

    static let accountKey = "humSyncAccount"
    static let documentKey = "humSyncDocument"
    static let firstChoiceKey = "humSyncFirstChoiceDone"
    static let historyEnabledKey = "humSyncHistoryEnabled"
    static let uploadedHistoryKey = "humSyncUploadedHistoryIDs"

    private var pushTask: Task<Void, Never>?
    private var cycleTask: Task<Void, Never>?
    private var pullTimer: Timer?
    private var observer: NSObjectProtocol?
    private var isApplying = false
    private var started = false

    init(
        makeAPI: @escaping () -> HumAPI = { .live },
        tokenStore: HumDeviceTokenStore = .live,
        settings: UserDefaults = .standard,
        meta: UserDefaults = AppStorageIsolation.accountDefaults,
        isEligible: @escaping @MainActor () -> Bool = { HumAccount.shared.isSignedIn && HumAccount.shared.profile?.hasPro == true },
        historyItems: @escaping @MainActor () -> [HumHistoryUpload] = { HumSync.completedHistory() },
        accountID: @escaping @MainActor () -> String? = {
            HumAccount.shared.isSignedIn ? HumAccount.shared.profile?.email.lowercased() : nil
        },
        now: @escaping () -> Date = { .now }
    ) {
        self.makeAPI = makeAPI
        self.tokenStore = tokenStore
        self.settings = settings
        self.meta = meta
        self.isEligible = isEligible
        self.historyItems = historyItems
        self.accountID = accountID
        self.now = now
        historyEnabled = meta.bool(forKey: Self.historyEnabledKey)
    }

    /// Sync state belongs to one account. Signing out, or into another account, forgets the
    /// timestamps, the first-sync choice and the history opt-in, so nothing from one account
    /// is ever uploaded to another.
    func bindToAccount() {
        let current = accountID()
        let stored = meta.string(forKey: Self.accountKey)
        if let current {
            if let stored, stored != current { resetState() }
            meta.set(current, forKey: Self.accountKey)
        } else if stored != nil {
            resetState()
        }
    }

    private func resetState() {
        pushTask?.cancel()
        for key in [Self.accountKey, Self.documentKey, Self.firstChoiceKey, Self.historyEnabledKey,
                    Self.historyUpdatedAtKey, Self.uploadedHistoryKey] {
            meta.removeObject(forKey: key)
        }
        historyEnabled = false
        lastHistoryRevision = nil
        status = .off
    }

    var localDocument: HumSyncDocument {
        get {
            meta.data(forKey: Self.documentKey).flatMap { try? JSONDecoder().decode(HumSyncDocument.self, from: $0) }
                ?? HumSyncDocument()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { meta.set(data, forKey: Self.documentKey) }
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: settings, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.localSettingsChanged() }
        }
        pullTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCycle() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCycle() }
        }
        scheduleCycle()
    }

    /// Signed in, signed out or the plan changed.
    func accountChanged() {
        bindToAccount()
        if !isEligible() {
            status = .off
            pushTask?.cancel()
            return
        }
        scheduleCycle()
    }

    /// A local edit: push 2 seconds after the last one. Edits are stamped when the sync runs,
    /// so typing a word in the dictionary doesn't record every half-typed prefix.
    private func localSettingsChanged() {
        guard !isApplying, isEligible(), status != .needsFirstChoice else { return }
        // Only the synced settings count. Sync's own bookkeeping lives in the same
        // preferences, and must not start another sync.
        let current = syncedSignature()
        guard current != lastSeenSignature else { return }
        lastSeenSignature = current
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.scheduleCycle()
        }
    }

    private var lastSeenSignature: String?

    /// True while a push is waiting for its 2-second pause (tests).
    var hasScheduledPush: Bool { pushTask != nil && pushTask?.isCancelled == false }

    /// The synced settings and dictionary words as one comparable string.
    private func syncedSignature() -> String {
        let values = HumSyncEngine.readValues(settings).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let words = HumSyncEngine.words(in: settings.string(forKey: DictationHints.dictionaryKey) ?? "")
        return (values + words).joined(separator: "\u{1F}")
    }

    private func stampedLocal() -> (HumSyncDocument, Bool) {
        lastSeenSignature = syncedSignature()
        return HumSyncEngine.stampLocalChanges(
            known: localDocument,
            values: HumSyncEngine.readValues(settings),
            dictionaryText: settings.string(forKey: DictationHints.dictionaryKey) ?? "",
            now: now())
    }

    /// One sync at a time. A request while one runs makes it run once more afterwards.
    private func scheduleCycle() {
        if cycleTask != nil { runAgain = true; return }
        cycleTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.runAgain = false
                await self.syncNow()
            } while self.runAgain
            self.cycleTask = nil
        }
    }

    private var runAgain = false

    /// Signed out or switched accounts while a request was out: drop its result.
    private func stillOwned(by owner: String?) -> Bool { accountID() == owner && isEligible() }

    // MARK: Sync

    func syncNow() async {
        bindToAccount()
        guard isEligible() else { status = .off; return }
        guard status != .needsFirstChoice else { return }
        let owner = accountID()
        let (stamped, _) = stampedLocal()
        localDocument = stamped
        status = .syncing
        let api = makeAPI()
        do {
            let remote = try await call(api) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner) else { return }

            if !meta.bool(forKey: Self.firstChoiceKey) {
                if remote.isEmpty {
                    meta.set(true, forKey: Self.firstChoiceKey)
                } else {
                    status = .needsFirstChoice
                    return
                }
            }
            try await exchangeRetryingConflict(local: stamped, remote: remote, api: api, owner: owner)
        } catch HumAPIError.noLocalToken {
            status = .off
        } catch {
            if stillOwned(by: owner) { status = .failed }
        }
    }

    /// 409 `conflict`: the account changed underneath (history deleted on another Mac).
    /// Pull again and redo the exchange once.
    private func exchangeRetryingConflict(
        local: HumSyncDocument, remote: HumSyncDocument, api: HumAPI, owner: String?
    ) async throws {
        do {
            try await exchange(local: local, remote: remote, api: api, owner: owner)
        } catch HumAPIError.conflict {
            let fresh = try await call(api) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner) else { return }
            try await exchange(local: localDocument, remote: fresh, api: api, owner: owner)
        }
    }

    private func exchange(
        local: HumSyncDocument, remote: HumSyncDocument, api: HumAPI, owner: String?
    ) async throws {
        var merged = HumSyncEngine.merge(local: local, remote: remote)
        var outgoing = HumSyncEngine.outgoing(local: local, remote: remote)
        if let change = resolveHistory(remote: remote) {
            outgoing.historyEnabled = change.enabled
            outgoing.historyUpdatedAt = change.at
        }
        outgoing.historyRevision = remote.historyRevision
        apply(merged)
        if !outgoing.isEmpty || outgoing.historyEnabled != nil {
            let changes = outgoing
            let echoed = try await call(api) { try await $0.putSync(token: $1, changes: changes) }
            guard stillOwned(by: owner) else { return }
            merged = HumSyncEngine.merge(local: merged, remote: echoed)
            apply(merged)
            _ = resolveHistory(remote: echoed)
        }
        if historyEnabled { try await uploadHistory(api: api, owner: owner) }
        if stillOwned(by: owner) { status = .synced(now()) }
    }

    /// The history switch has its own timestamp and the newest change wins. Adopts the
    /// account's value when it is newer; returns this Mac's change when this Mac's is newer.
    private func resolveHistory(remote: HumSyncDocument) -> (enabled: Bool, at: Date)? {
        let localAt = historyUpdatedAt
        if let value = remote.historyEnabled {
            let remoteAt = remote.historyUpdatedAt ?? .distantPast
            if localAt == nil || remoteAt >= localAt! {
                if value != historyEnabled || localAt != remote.historyUpdatedAt {
                    if !value, historyEnabled { meta.removeObject(forKey: Self.uploadedHistoryKey) }
                    setHistoryLocally(value, at: remote.historyUpdatedAt)
                }
                return nil
            }
            return value == historyEnabled ? nil : (historyEnabled, localAt!)
        }
        return localAt.map { (historyEnabled, $0) }
    }

    /// Writes the merged values into the app's settings without treating them as local edits.
    /// Edits made while the request was out are stamped first and win over the older merge.
    private func apply(_ result: HumSyncDocument) {
        let (fresh, _) = stampedLocal()
        // `merge` gives ties to its second argument: here that is the user's fresh edit.
        writeSettings(HumSyncEngine.merge(local: result, remote: fresh))
    }

    private func writeSettings(_ merged: HumSyncDocument) {
        isApplying = true
        defer { isApplying = false }
        let current = HumSyncEngine.readValues(settings)
        for (key, entry) in merged.settings where current[key] != entry.value {
            HumSyncEngine.writeValue(entry.value, remoteKey: key, to: settings)
        }
        let text = settings.string(forKey: DictationHints.dictionaryKey) ?? ""
        let next = HumSyncEngine.dictionaryText(current: text, merged: merged)
        if HumSyncEngine.words(in: text) != HumSyncEngine.words(in: next) {
            settings.set(next, forKey: DictationHints.dictionaryKey)
        }
        var stored = merged
        stored.historyEnabled = nil
        stored.historyUpdatedAt = nil
        stored.historyRevision = nil
        localDocument = stored
        lastSeenSignature = syncedSignature()
    }

    /// The first-sync question: keep this Mac's settings, or use the account's.
    func chooseFirstSync(keepThisMac: Bool) async {
        bindToAccount()
        guard isEligible() else { return }
        let owner = accountID()
        let api = makeAPI()
        status = .syncing
        do {
            let remote = try await call(api) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner) else { return }
            let (stamped, _) = stampedLocal()
            meta.set(true, forKey: Self.firstChoiceKey)
            if keepThisMac {
                let local = HumSyncEngine.keepThisMac(local: stamped, remote: remote, now: now())
                localDocument = local
                try await exchangeRetryingConflict(local: local, remote: remote, api: api, owner: owner)
            } else {
                // The account's settings and dictionary replace this Mac's.
                var adopted = remote
                adopted.historyEnabled = nil
                writeSettings(adopted)
                try await exchangeRetryingConflict(local: adopted, remote: remote, api: api, owner: owner)
            }
        } catch HumAPIError.noLocalToken {
            status = .off
        } catch {
            if stillOwned(by: owner) { status = .failed }
        }
    }

    // MARK: History (opt-in, text only)

    func setHistoryEnabled(_ enabled: Bool) async {
        bindToAccount()
        guard isEligible() else { return }
        let owner = accountID()
        setHistoryLocally(enabled, at: now())
        let api = makeAPI()
        do {
            try await pushHistorySwitch(api: api, owner: owner)
            if historyEnabled { try await uploadHistory(api: api, owner: owner) }
        } catch HumAPIError.noLocalToken {
            return
        } catch {
            if stillOwned(by: owner) { status = .failed }
        }
    }

    /// Sends this Mac's history switch with the last known history revision. On 409 (history
    /// was deleted on another Mac since) pull again: if the account's change is newer it wins,
    /// otherwise send once more with the fresh revision.
    private func pushHistorySwitch(api: HumAPI, owner: String?) async throws {
        var change = HumSyncDocument(historyEnabled: historyEnabled, historyUpdatedAt: historyUpdatedAt ?? now())
        change.historyRevision = lastHistoryRevision
        do {
            let sent = change
            let echoed = try await call(api) { try await $0.putSync(token: $1, changes: sent) }
            _ = resolveHistory(remote: echoed)
        } catch HumAPIError.conflict {
            let fresh = try await call(api) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner), resolveHistory(remote: fresh) != nil else { return }
            change.historyRevision = fresh.historyRevision
            let sent = change
            let echoed = try await call(api) { try await $0.putSync(token: $1, changes: sent) }
            _ = resolveHistory(remote: echoed)
        }
    }

    /// Deletes the account's copy and turns history sync off on every Mac.
    func deleteSyncedHistory() async {
        bindToAccount()
        guard isEligible(), !isDeletingHistory else { return }
        isDeletingHistory = true
        defer { isDeletingHistory = false }
        let owner = accountID()
        let api = makeAPI()
        // Off everywhere first, so no Mac re-uploads between the two calls.
        setHistoryLocally(false, at: now())
        meta.removeObject(forKey: Self.uploadedHistoryKey)
        do {
            try await pushHistorySwitch(api: api, owner: owner)
            try await call(api) { try await $0.deleteHistory(token: $1) }
        } catch {
            status = .failed
        }
    }

    static let historyUpdatedAtKey = "humSyncHistoryUpdatedAt"

    /// When the history switch last changed (here, or the account's change this Mac adopted).
    private var historyUpdatedAt: Date? {
        meta.object(forKey: Self.historyUpdatedAtKey) as? Date
    }

    private func setHistoryLocally(_ enabled: Bool, at date: Date?) {
        historyEnabled = enabled
        meta.set(enabled, forKey: Self.historyEnabledKey)
        if let date { meta.set(date, forKey: Self.historyUpdatedAtKey) } else { meta.removeObject(forKey: Self.historyUpdatedAtKey) }
    }

    private func uploadHistory(api: HumAPI, owner: String?) async throws {
        var uploaded = Set(meta.stringArray(forKey: Self.uploadedHistoryKey) ?? [])
        var queue = historyItems().filter { !uploaded.contains($0.clientId) }
            .chunked(into: 50)
        while !queue.isEmpty {
            guard stillOwned(by: owner), historyEnabled else { return }
            let batch = queue.removeFirst()
            do {
                try await call(api) { try await $0.uploadHistory(token: $1, items: batch) }
            } catch HumAPIError.tooLarge where batch.count > 1 {
                // Too large: send it in two halves.
                let half = batch.count / 2
                queue.insert(contentsOf: [Array(batch[..<half]), Array(batch[half...])], at: 0)
                continue
            } catch HumAPIError.tooLarge {
                // One entry the server will never take: skip it rather than block the rest.
            } catch HumAPIError.historyDisabled {
                // The account has history off (another Mac deleted it): stop, and let the next
                // pull bring the account's switch and its time.
                meta.removeObject(forKey: Self.uploadedHistoryKey)
                setHistoryLocally(false, at: nil)
                scheduleCycle()
                return
            }
            guard stillOwned(by: owner) else { return }
            uploaded.formUnion(batch.map(\.clientId))
            meta.set(Array(uploaded), forKey: Self.uploadedHistoryKey)
        }
    }

    static func completedHistory() -> [HumHistoryUpload] {
        HistoryService.shared.items
            .filter { !$0.isFailed && !$0.transcript.isEmpty }
            .map {
                HumHistoryUpload(
                    clientId: $0.id.uuidString, text: $0.transcript,
                    createdAt: ($0.date.timeIntervalSince1970 * 1000).rounded(), appName: nil, wordCount: $0.wordCount)
            }
    }

    /// Last `X-Hum-History-Revision` seen from a pull.
    private var lastHistoryRevision: String?

    /// One authorized call off the main thread, with the rotated-token fallback. Remembers the
    /// history revision of every sync reply.
    @discardableResult
    private func call<T: Sendable>(
        _ api: HumAPI, _ body: @escaping @Sendable (HumAPI, String) async throws -> T
    ) async throws -> T {
        let store = tokenStore
        let result = try await Task.detached(priority: .utility) {
            try await store.withToken { try await body(api, $0) }
        }.value
        if let doc = result as? HumSyncDocument, let revision = doc.historyRevision { lastHistoryRevision = revision }
        return result
    }

    // MARK: Previews

    #if DEBUG
    func setPreviewStatus(_ status: Status, history: Bool) {
        self.status = status
        historyEnabled = history
    }
    #endif
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
