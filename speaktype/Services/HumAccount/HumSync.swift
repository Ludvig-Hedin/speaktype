import AppKit
import Combine
import Foundation
import KeyboardShortcuts

// MARK: - Engine (pure, testable)

/// Sync rules (plan section 11): an allowlist of settings plus the personal dictionary, each
/// entry with its own timestamp so the newest change to that entry wins. Removed words keep a
/// deletion marker so they stay removed. Never keys, consent, microphone or model choices.
nonisolated enum HumSyncEngine {
    enum Kind { case string, bool, hotkey }

    struct Field {
        let remoteKey: String
        let localKey: String
        let kind: Kind
    }

    static let allowlist: [Field] = [
        Field(remoteKey: "hotkey", localKey: "selectedHotkey", kind: .hotkey),
        Field(remoteKey: "spokenLanguage", localKey: DictationHints.languageKey, kind: .string),
        Field(remoteKey: "polishEnabled", localKey: WritingPolishUserDefaults.enabledKey, kind: .bool),
        Field(remoteKey: "polishStyle", localKey: WritingPolishUserDefaults.presetKey, kind: .string),
        Field(remoteKey: "removeFillerWords", localKey: WritingPolishUserDefaults.removeFillersKey, kind: .bool),
    ]

    static var localKeys: Set<String> {
        Set(allowlist.map(\.localKey) + [DictationHints.dictionaryKey, CustomShortcutStorage.keyCodeKey, CustomShortcutStorage.modifiersKey])
    }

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
            case .hotkey:
                guard let preset = raw as? String else { continue }
                // A custom hotkey travels with its key so the other Mac can use it.
                if preset == "custom", let keyCode = defaults.object(forKey: CustomShortcutStorage.keyCodeKey) as? Int,
                   keyCode != CustomShortcutStorage.notSet {
                    values[field.remoteKey] = .object([
                        "preset": .string(preset),
                        "keyCode": .number(Double(keyCode)),
                        "modifiers": .number(Double(defaults.integer(forKey: CustomShortcutStorage.modifiersKey))),
                    ])
                } else {
                    values[field.remoteKey] = .string(preset)
                }
            }
        }
        return values
    }

    @MainActor
    static func writeValue(_ value: HumSyncValue, remoteKey: String, to defaults: UserDefaults) {
        writeValue(value, remoteKey: remoteKey, to: defaults,
                   meetingShortcut: KeyboardShortcuts.getShortcut(for: .toggleMeeting))
    }

    @MainActor
    static func writeValue(
        _ value: HumSyncValue, remoteKey: String, to defaults: UserDefaults,
        meetingShortcut: KeyboardShortcuts.Shortcut?
    ) {
        guard let field = allowlist.first(where: { $0.remoteKey == remoteKey }) else { return }
        switch (field.kind, value) {
        case (.string, .string(let s)): defaults.set(s, forKey: field.localKey)
        case (.bool, .bool(let b)): defaults.set(b, forKey: field.localKey)
        case (.hotkey, .string(let preset)):
            // "custom" without its key would leave this Mac with a hotkey that never fires.
            guard let option = HotkeyOption(rawValue: preset) else { return }
            let keyCode = defaults.object(forKey: CustomShortcutStorage.keyCodeKey) as? Int ?? CustomShortcutStorage.notSet
            guard option != .custom || keyCode != CustomShortcutStorage.notSet,
                  !option.conflicts(with: meetingShortcut, customKeyCode: keyCode,
                                    customModifiers: defaults.integer(forKey: CustomShortcutStorage.modifiersKey)) else { return }
            defaults.set(preset, forKey: field.localKey)
        case (.hotkey, .object(let parts)):
            guard case .string(let preset)? = parts["preset"], let option = HotkeyOption(rawValue: preset) else { return }
            if option == .custom {
                // Values from another Mac are checked before they reach the hotkey monitor.
                guard case .number(let rawKey)? = parts["keyCode"], let keyCode = Int(exactly: rawKey),
                      (0...0xFFFF).contains(keyCode) else { return }
                var modifiers = 0
                if case .number(let rawMods)? = parts["modifiers"] {
                    guard let mods = UInt(exactly: rawMods), mods <= UInt(UInt32.max) else { return }
                    modifiers = Int(NSEvent.ModifierFlags(rawValue: mods)
                        .intersection(CustomShortcutStorage.relevantModifiers).rawValue)
                }
                guard !option.conflicts(with: meetingShortcut, customKeyCode: keyCode, customModifiers: modifiers) else {
                    return
                }
                defaults.set(keyCode, forKey: CustomShortcutStorage.keyCodeKey)
                defaults.set(modifiers, forKey: CustomShortcutStorage.modifiersKey)
            } else if option.conflicts(with: meetingShortcut, customKeyCode: 0, customModifiers: 0) {
                return
            }
            defaults.set(preset, forKey: field.localKey)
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
        // Words are one entry whatever their capitals ("Polar" and "polar"), as in the editor.
        let l = byWord(local.dictionary), r = byWord(remote.dictionary)
        for word in Set(l.keys).union(r.keys) {
            switch (l[word], r[word]) {
            case let (a?, b?):
                let winner = a.entry.updatedAt > b.entry.updatedAt ? a : b
                out.dictionary[winner.key] = winner.entry
            case let (a?, nil): out.dictionary[a.key] = a.entry
            case let (nil, b?): out.dictionary[b.key] = b.entry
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
        let r = byWord(remote.dictionary)
        for (lower, mine) in byWord(local.dictionary) where (r[lower]?.entry.updatedAt ?? .distantPast) < mine.entry.updatedAt {
            out.dictionary[mine.key] = mine.entry
        }
        return out
    }

    /// Dictionary entries keyed by the lowercased word. Two spellings on one side: the newest
    /// wins, and on a tie the live word wins.
    static func byWord(_ dictionary: [String: HumSyncWord]) -> [String: (key: String, entry: HumSyncWord)] {
        var out: [String: (key: String, entry: HumSyncWord)] = [:]
        for (key, entry) in dictionary {
            let lower = key.lowercased()
            if let seen = out[lower] {
                let newer = entry.updatedAt > seen.entry.updatedAt
                    || (entry.updatedAt == seen.entry.updatedAt && seen.entry.deleted && !entry.deleted)
                if !newer { continue }
            }
            out[lower] = (key, entry)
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
    static let shared = HumSync(
        meetingHistory: { HistoryService.shared }, accountSession: { HumAccount.shared.session })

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
    /// This Mac uploaded history that may still be in the account (keeps "Delete synced
    /// history" available after history sync is turned off, or after a delete that failed).
    @Published private(set) var hasSyncedHistory: Bool
    @Published private(set) var isDeletingHistory = false

    var makeAPI: () -> HumAPI
    let tokenStore: HumDeviceTokenStore
    /// Where the synced settings live (the app's own preferences).
    let settings: UserDefaults
    /// Sync bookkeeping: timestamps, first-sync choice, uploaded history ids.
    let meta: UserDefaults
    var isEligible: @MainActor () -> Bool
    var historyItems: @MainActor () -> [HumHistoryUpload]
    private let meetingHistory: @MainActor () -> HistoryService?
    /// Which account the stored sync state belongs to (nil when signed out).
    var accountID: @MainActor () -> String?
    private let accountSession: @MainActor () -> Int
    var now: () -> Date

    static let accountKey = "humSyncAccount"
    static let documentKey = "humSyncDocument"
    static let firstChoiceKey = "humSyncFirstChoiceDone"
    static let historyEnabledKey = "humSyncHistoryEnabled"
    static let uploadedHistoryKey = "humSyncUploadedHistoryIDs"
    static let meetingVersionsKey = "humSyncMeetingVersions"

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
        isEligible: @escaping @MainActor () -> Bool = { HumAccount.shared.isSignedIn && HumAccount.shared.profile?.syncEnabled == true },
        historyItems: @escaping @MainActor () -> [HumHistoryUpload] = { HumSync.completedHistory() },
        meetingHistory: @escaping @MainActor () -> HistoryService? = { nil },
        accountID: @escaping @MainActor () -> String? = {
            HumAccount.shared.isSignedIn ? HumAccount.shared.profile?.email.lowercased() : nil
        },
        accountSession: @escaping @MainActor () -> Int = { 0 },
        now: @escaping () -> Date = { .now }
    ) {
        self.makeAPI = makeAPI
        self.tokenStore = tokenStore
        self.settings = settings
        self.meta = meta
        self.isEligible = isEligible
        self.historyItems = historyItems
        self.meetingHistory = meetingHistory
        self.accountID = accountID
        self.accountSession = accountSession
        self.now = now
        historyEnabled = meta.bool(forKey: Self.historyEnabledKey)
        hasSyncedHistory = meta.bool(forKey: Self.hasSyncedHistoryKey)
        if let legacyOwner = meta.string(forKey: Self.deletePendingKey) {
            setDeletePending(true, for: legacyOwner)
            meta.removeObject(forKey: Self.deletePendingKey)
        }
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
            // This account still has a delete waiting: keep its button.
            if pendingDeletes.contains(current) { hasSyncedHistory = true }
        } else if stored != nil {
            resetState()
        }
    }

    private func resetState() {
        pushTask?.cancel()
        bindingGeneration += 1
        historyGeneration += 1
        rejectedHistory.removeAll()
        isDeletingHistory = false
        for key in [Self.accountKey, Self.documentKey, Self.firstChoiceKey, Self.historyEnabledKey,
                    Self.historyUpdatedAtKey, Self.historyRevisionKey, Self.uploadedHistoryKey,
                    Self.hasSyncedHistoryKey, Self.meetingVersionsKey] {
            meta.removeObject(forKey: key)
        }
        historyEnabled = false
        hasSyncedHistory = false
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

    private struct Owner: Sendable {
        let id: String
        let session: Int
        let binding: Int
    }

    private var bindingGeneration = 0
    private var historyGeneration = 0

    private var currentOwner: Owner? {
        guard isEligible(), let id = accountID() else { return nil }
        return Owner(id: id, session: accountSession(), binding: bindingGeneration)
    }

    private func stillOwned(by owner: Owner, history epoch: Int? = nil) -> Bool {
        guard let current = currentOwner,
              current.id == owner.id, current.binding == owner.binding, current.session == owner.session else { return false }
        return epoch == nil || epoch == historyGeneration
    }

    // MARK: Sync

    func syncNow() async {
        bindToAccount()
        guard let owner = currentOwner else { status = .off; return }
        guard status != .needsFirstChoice || pendingDeletes.contains(owner.id) else { return }
        let (stamped, _) = stampedLocal()
        localDocument = stamped
        status = .syncing
        let api = makeAPI()
        do {
            // Pull after retrying a delete, so the switch and revision reflect the deletion.
            await retryPendingDelete(api: api, owner: owner)
            let remote = try await call(api, owner: owner) { try await $0.getSync(token: $1) }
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
            if stillOwned(by: owner) { status = .off }
        } catch {
            if stillOwned(by: owner) { status = .failed }
        }
    }

    /// 409 `conflict`: the account changed underneath (history deleted on another Mac).
    /// Pull again and redo the exchange once.
    private func exchangeRetryingConflict(
        local: HumSyncDocument, remote: HumSyncDocument, api: HumAPI, owner: Owner
    ) async throws {
        do {
            try await exchange(local: local, remote: remote, api: api, owner: owner)
        } catch HumAPIError.conflict {
            let fresh = try await call(api, owner: owner) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner) else { return }
            try await exchange(local: localDocument, remote: fresh, api: api, owner: owner)
        }
    }

    private func exchange(
        local: HumSyncDocument, remote: HumSyncDocument, api: HumAPI, owner: Owner
    ) async throws {
        let merged = apply(HumSyncEngine.merge(local: local, remote: remote))
        var outgoing = HumSyncEngine.outgoing(local: merged, remote: remote)
        if let change = resolveHistory(remote: remote) {
            outgoing.historyEnabled = change.enabled
            outgoing.historyUpdatedAt = change.at
        }
        // A pushed "on" carries the revision this Mac saw when the user turned it on, so the
        // server refuses it (409) if history was deleted since.
        outgoing.historyRevision = outgoing.historyEnabled == true ? storedHistoryRevision : remote.historyRevision
        if !outgoing.isEmpty || outgoing.historyEnabled != nil {
            let changes = outgoing
            let epoch = historyGeneration
            let echoed = try await call(api, owner: owner) { try await $0.putSync(token: $1, changes: changes) }
            guard stillOwned(by: owner) else { return }
            apply(HumSyncEngine.merge(local: merged, remote: echoed))
            if stillOwned(by: owner, history: epoch) { _ = resolveHistory(remote: echoed) }
        }
        if historyEnabled { try await syncHistory(api: api, owner: owner) }
        if stillOwned(by: owner) { status = .synced(now()) }
    }

    /// The history switch has its own timestamp and the newest change wins, with two rules:
    /// - A deletion on the account since this Mac turned history on (the account's history
    ///   revision moved) always wins, whatever the clocks say.
    /// - Another Mac turning history on never starts uploading here: each Mac opts in itself.
    /// Returns this Mac's change when it is the one to send.
    private func resolveHistory(remote: HumSyncDocument) -> (enabled: Bool, at: Date)? {
        let localAt = historyUpdatedAt
        guard let value = remote.historyEnabled else { return localAt.map { (historyEnabled, $0) } }
        let deletedSince = historyEnabled && !value && remote.historyRevision != nil
            && remote.historyRevision != (storedHistoryRevision ?? "0")
        let accountNewer = localAt == nil || (remote.historyUpdatedAt ?? .distantPast) >= localAt!
        if accountNewer || deletedSince {
            if !value, historyEnabled {
                meta.removeObject(forKey: Self.uploadedHistoryKey)
                setHistoryLocally(false, at: remote.historyUpdatedAt, revision: remote.historyRevision)
            }
            return nil
        }
        return value == historyEnabled ? nil : (historyEnabled, localAt!)
    }

    /// Writes the merged values into the app's settings without treating them as local edits.
    /// Edits made while the request was out are stamped first and win over the older merge.
    @discardableResult
    private func apply(_ result: HumSyncDocument) -> HumSyncDocument {
        let baseline = localDocument
        let (fresh, _) = stampedLocal()
        // Only edits made since the baseline get priority on a tie.
        let priorWords = HumSyncEngine.byWord(baseline.dictionary)
        var edited = HumSyncDocument(
            settings: fresh.settings.filter { baseline.settings[$0.key] != $0.value },
            dictionary: fresh.dictionary.filter { priorWords[$0.key.lowercased()]?.entry != $0.value })
        // The wire uses milliseconds. Give a genuinely new edit one millisecond on a tie
        // so the server will also accept it when we send the merge back.
        for (key, setting) in edited.settings where result.settings[key]?.updatedAt == setting.updatedAt {
            edited.settings[key]?.updatedAt = setting.updatedAt.addingTimeInterval(0.001)
        }
        let mergedWords = HumSyncEngine.byWord(result.dictionary)
        for (word, entry) in edited.dictionary where mergedWords[word.lowercased()]?.entry.updatedAt == entry.updatedAt {
            edited.dictionary[word]?.updatedAt = entry.updatedAt.addingTimeInterval(0.001)
        }
        let merged = HumSyncEngine.merge(local: result, remote: edited)
        writeSettings(merged)
        return merged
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
        if let incoming = merged.settings["hotkey"] {
            // Remember the effective local shortcut at the incoming timestamp if we rejected
            // a collision, so the next sync does not publish this Mac's fallback as an edit.
            stored.settings["hotkey"] = HumSyncEngine.readValues(settings)["hotkey"].map {
                HumSyncSetting(value: $0, updatedAt: incoming.updatedAt)
            }
        }
        stored.historyEnabled = nil
        stored.historyUpdatedAt = nil
        stored.historyRevision = nil
        localDocument = stored
        lastSeenSignature = syncedSignature()
    }

    /// The first-sync question: keep this Mac's settings, or use the account's.
    func chooseFirstSync(keepThisMac: Bool) async {
        bindToAccount()
        guard let owner = currentOwner else { return }
        let api = makeAPI()
        status = .syncing
        do {
            let remote = try await call(api, owner: owner) { try await $0.getSync(token: $1) }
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
            if stillOwned(by: owner) { status = .off }
        } catch {
            if stillOwned(by: owner) { status = .failed }
        }
    }

    // MARK: History (opt-in, text only)

    func setHistoryEnabled(_ enabled: Bool) async {
        bindToAccount()
        guard let owner = currentOwner, !isDeletingHistory else { return }
        setHistoryLocally(enabled, at: now(), revision: lastHistoryRevision)
        let epoch = historyGeneration
        if enabled { setDeletePending(false, for: owner.id) }
        let api = makeAPI()
        do {
            try await pushHistorySwitch(api: api, owner: owner, epoch: epoch)
            if historyEnabled, stillOwned(by: owner, history: epoch) { try await syncHistory(api: api, owner: owner) }
        } catch HumAPIError.noLocalToken {
            return
        } catch {
            if stillOwned(by: owner, history: epoch) { status = .failed }
        }
    }

    /// Sends the user's history switch with the revision this Mac last saw. On 409 (history was
    /// deleted on another Mac since that pull) pull again: if the account's change is newer it
    /// wins, otherwise the user's just-made choice is sent again with the fresh revision.
    private func pushHistorySwitch(api: HumAPI, owner: Owner, epoch: Int) async throws {
        var change = HumSyncDocument(historyEnabled: historyEnabled, historyUpdatedAt: historyUpdatedAt ?? now())
        change.historyRevision = storedHistoryRevision
        do {
            let sent = change
            _ = try await call(api, owner: owner, history: epoch) { try await $0.putSync(token: $1, changes: sent) }
        } catch HumAPIError.conflict {
            let fresh = try await call(api, owner: owner, history: epoch) { try await $0.getSync(token: $1) }
            guard stillOwned(by: owner, history: epoch) else { return }
            if let at = fresh.historyUpdatedAt, let mine = historyUpdatedAt, at > mine {
                if fresh.historyEnabled == false, historyEnabled {
                    meta.removeObject(forKey: Self.uploadedHistoryKey)
                    setHistoryLocally(false, at: at, revision: fresh.historyRevision)
                }
                return
            }
            meta.set(fresh.historyRevision, forKey: Self.historyRevisionKey)
            change.historyRevision = fresh.historyRevision
            let sent = change
            _ = try await call(api, owner: owner, history: epoch) { try await $0.putSync(token: $1, changes: sent) }
        }
    }

    /// Deletes the account's copy and turns history sync off on every Mac. A delete that fails
    /// is retried on the next sync.
    func deleteSyncedHistory() async {
        bindToAccount()
        guard let owner = currentOwner, !isDeletingHistory else { return }
        isDeletingHistory = true
        defer {
            if stillOwned(by: owner) { isDeletingHistory = false }
        }
        let api = makeAPI()
        // Off everywhere first, so no Mac re-uploads between the two calls.
        setHistoryLocally(false, at: now(), revision: lastHistoryRevision)
        let epoch = historyGeneration
        meta.removeObject(forKey: Self.uploadedHistoryKey)
        // Kept per account through sign-out, and retried when that account syncs again.
        setDeletePending(true, for: owner.id)
        hasSyncedHistory = true
        do {
            try await pushHistorySwitch(api: api, owner: owner, epoch: epoch)
            try await deleteRemoteHistory(api: api, owner: owner, epoch: epoch)
        } catch {
            if stillOwned(by: owner, history: epoch) { status = .failed }
        }
    }

    private func deleteRemoteHistory(api: HumAPI, owner: Owner, epoch: Int) async throws {
        guard stillOwned(by: owner, history: epoch), pendingDeletes.contains(owner.id) else { return }
        try await call(api, owner: owner, history: epoch) { try await $0.deleteHistory(token: $1) }
        guard stillOwned(by: owner, history: epoch) else { return }
        setDeletePending(false, for: owner.id)
        meta.removeObject(forKey: Self.hasSyncedHistoryKey)
        hasSyncedHistory = false
    }

    private func retryPendingDelete(api: HumAPI, owner: Owner) async {
        guard pendingDeletes.contains(owner.id), !isDeletingHistory else { return }
        isDeletingHistory = true
        defer {
            if stillOwned(by: owner) { isDeletingHistory = false }
        }
        try? await deleteRemoteHistory(api: api, owner: owner, epoch: historyGeneration)
    }

    private var pendingDeletes: Set<String> { Set(meta.stringArray(forKey: Self.pendingDeletesKey) ?? []) }

    private func setDeletePending(_ pending: Bool, for owner: String) {
        var accounts = pendingDeletes
        if pending { accounts.insert(owner) } else { accounts.remove(owner) }
        meta.set(accounts.sorted(), forKey: Self.pendingDeletesKey)
    }

    static let historyUpdatedAtKey = "humSyncHistoryUpdatedAt"
    static let historyRevisionKey = "humSyncHistoryRevision"
    static let hasSyncedHistoryKey = "humSyncHasSyncedHistory"
    static let deletePendingKey = "humSyncHistoryDeletePending"
    static let pendingDeletesKey = "humSyncHistoryPendingDeletes"

    /// When the history switch last changed (here, or the account's change this Mac adopted).
    private var historyUpdatedAt: Date? {
        meta.object(forKey: Self.historyUpdatedAtKey) as? Date
    }

    /// The account's history revision when the switch last changed here.
    private var storedHistoryRevision: String? { meta.string(forKey: Self.historyRevisionKey) }

    private func setHistoryLocally(_ enabled: Bool, at date: Date?, revision: String? = nil) {
        historyGeneration += 1
        historyEnabled = enabled
        meta.set(enabled, forKey: Self.historyEnabledKey)
        if let date { meta.set(date, forKey: Self.historyUpdatedAtKey) } else { meta.removeObject(forKey: Self.historyUpdatedAtKey) }
        if let revision { meta.set(revision, forKey: Self.historyRevisionKey) }
    }

    private func syncHistory(api: HumAPI, owner: Owner) async throws {
        let epoch = historyGeneration
        do {
            try await uploadHistory(api: api, owner: owner, epoch: epoch)
            guard historyEnabled, stillOwned(by: owner, history: epoch), let history = meetingHistory() else { return }
            try await syncMeetings(api: api, owner: owner, epoch: epoch, history: history)
        } catch is CancellationError where !stillOwned(by: owner, history: epoch) {
            return
        } catch HumAPIError.historyDisabled {
            guard stillOwned(by: owner, history: epoch) else { return }
            setHistoryLocally(false, at: nil)
            scheduleCycle()
        }
    }

    private var syncingMeetings = false

    private func syncMeetings(api: HumAPI, owner: Owner, epoch: Int, history: HistoryService) async throws {
        guard !syncingMeetings else { return }
        syncingMeetings = true
        defer { syncingMeetings = false }
        await history.waitForStartup()
        guard stillOwned(by: owner, history: epoch), historyEnabled else { return }

        var known = meta.data(forKey: Self.meetingVersionsKey)
            .flatMap { try? JSONDecoder().decode([UUID: HumMeetingVersion].self, from: $0) } ?? [:]
        let previous = known
        let allIDs = Set(history.items.map(\.id))
        let localItems = history.items.filter {
            $0.isMeeting == true && !$0.isFailed &&
                ($0.meetingDetails?.account == nil || $0.meetingDetails?.account == owner.id)
        }
        let expected = Dictionary(uniqueKeysWithValues: localItems.map { ($0.id, $0) })
        let clock = HumMeetingNote.milliseconds(now())
        let scanStarted = Date.now
        var pending = try await Task.detached(priority: .utility) {
            var notes: [UUID: HumMeetingNote] = [:]
            for item in localItems {
                notes[item.id] = try HumMeetingSync.localNote(item, known: previous[item.id], now: clock)
            }
            for (id, version) in previous where !allIDs.contains(id) {
                let updatedAt = version.deleted ? version.updatedAt : max(clock, version.updatedAt + 1)
                notes[id] = HumMeetingNote.tombstone(id: id, createdAt: version.createdAt, updatedAt: updatedAt)
            }
            return notes
        }.value
        guard stillOwned(by: owner, history: epoch), historyEnabled else { return }

        var cursor: String?
        repeat {
            let next = cursor
            let page = try await call(api, owner: owner, history: epoch) { try await $0.meetings(token: $1, cursor: next) }
            guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
            for remote in page.items {
                guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
                let id = remote.clientId
                let local = pending[id]
                if let local, local.wins(over: remote) { continue }
                pending.removeValue(forKey: id)
                // Historical rows of another kind or a meeting currently being retried
                // must never be replaced by an incoming record.
                if allIDs.contains(id) && expected[id] == nil { continue }
                if local != remote {
                    let applied = await history.applySyncedMeeting(remote, expected: expected[id], owner: owner.id,
                                                                   sidecarsReadBefore: scanStarted)
                    guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
                    guard applied else { continue }
                }
                known[id] = HumMeetingVersion(remote)
                markHistorySynced()
            }
            cursor = page.cursor
        } while cursor != nil

        // A meeting can be edited/deleted while pages are on the wire. Never send
        // that stale live snapshot. The next cycle reads the edit or deletion.
        let current = Dictionary(uniqueKeysWithValues: history.items.map { ($0.id, $0) })
        let candidates = pending.values.filter { item in
            if item.deleted { return current[item.clientId] == nil }
            guard let before = expected[item.clientId], let after = current[item.clientId] else { return false }
            return before.meetingDetails == after.meetingDetails && before.transcript == after.transcript &&
                before.summary == after.summary && before.duration == after.duration && !after.isFailed
        }
        let outgoing = await Task.detached(priority: .utility) {
            candidates.filter(\.fitsWireLimits)
        }.value
        guard stillOwned(by: owner, history: epoch), historyEnabled else { return }

        // Remember locally observed versions before sending so a lost response
        // still yields a tombstone if the user deletes a just-uploaded meeting.
        for item in outgoing { known[item.clientId] = HumMeetingVersion(item) }
        if let data = try? JSONEncoder().encode(known) { meta.set(data, forKey: Self.meetingVersionsKey) }
        for batch in outgoing.chunked(into: 5) {
            guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
            try await call(api, owner: owner, history: epoch) { try await $0.uploadMeetings(token: $1, items: batch) }
            guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
            markHistorySynced()
        }
        if outgoing.count != candidates.count { throw HumAPIError.tooLarge }
    }

    private func markHistorySynced() {
        meta.set(true, forKey: Self.hasSyncedHistoryKey)
        hasSyncedHistory = true
    }

    // Keep fingerprints in memory so rejected transcripts are never copied into preferences.
    private var rejectedHistory: [String: Int] = [:]

    private func uploadHistory(api: HumAPI, owner: Owner, epoch: Int) async throws {
        guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
        var uploaded = Set(meta.stringArray(forKey: Self.uploadedHistoryKey) ?? [])
        let items = historyItems()
        let ids = Set(items.map(\.clientId))
        rejectedHistory = rejectedHistory.filter { ids.contains($0.key) }
        var queue = items.filter {
            !uploaded.contains($0.clientId) && rejectedHistory[$0.clientId] != $0.hashValue
        }.chunked(into: 50)
        while !queue.isEmpty {
            guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
            let batch = queue.removeFirst()
            do {
                try await call(api, owner: owner, history: epoch) { try await $0.uploadHistory(token: $1, items: batch) }
            } catch HumAPIError.tooLarge {
                guard stillOwned(by: owner, history: epoch) else { return }
                if batch.count == 1, let item = batch.first {
                    rejectedHistory[item.clientId] = item.hashValue
                } else {
                    let half = batch.count / 2
                    queue.insert(contentsOf: [Array(batch[..<half]), Array(batch[half...])], at: 0)
                }
                continue
            } catch HumAPIError.historyDisabled {
                guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
                // Pull the account's updated switch and its timestamp on the next cycle.
                meta.removeObject(forKey: Self.uploadedHistoryKey)
                setHistoryLocally(false, at: nil)
                scheduleCycle()
                return
            }
            guard stillOwned(by: owner, history: epoch), historyEnabled else { return }
            uploaded.formUnion(batch.map(\.clientId))
            meta.set(Array(uploaded), forKey: Self.uploadedHistoryKey)
            markHistorySynced()
        }
    }

    static func completedHistory() -> [HumHistoryUpload] {
        let history = HistoryService.shared
        return completedHistory(items: history.items, processing: history.retryingItemIDs)
    }

    static func completedHistory(items: [HistoryItem], processing: Set<UUID>) -> [HumHistoryUpload] {
        items
            .filter { $0.isMeeting != true && !$0.isFailed && !$0.transcript.isEmpty && !processing.contains($0.id) }
            .map {
                HumHistoryUpload(
                    clientId: $0.id.uuidString, text: $0.transcript,
                    createdAt: ($0.date.timeIntervalSince1970 * 1000).rounded(), appName: nil, wordCount: $0.wordCount)
            }
    }

    /// Last `X-Hum-History-Revision` seen from a pull.
    private var lastHistoryRevision: String?

    /// Check ownership on both sides of the Keychain read and before the fallback token.
    @discardableResult
    private func call<T: Sendable>(
        _ api: HumAPI, owner: Owner, history epoch: Int? = nil,
        _ body: @escaping @Sendable (HumAPI, String) async throws -> T
    ) async throws -> T {
        guard stillOwned(by: owner, history: epoch) else { throw CancellationError() }
        let store = tokenStore
        let credential = await Task.detached(priority: .utility) { store.read() }.value
        guard stillOwned(by: owner, history: epoch) else { throw CancellationError() }
        guard let credential else { throw HumAPIError.noLocalToken }
        let result = try await Task.detached(priority: .utility) {
            try await store.withToken(credential) { token in
                guard await self.stillOwned(by: owner, history: epoch) else { throw CancellationError() }
                return try await body(api, token)
            }
        }.value
        guard stillOwned(by: owner, history: epoch) else { throw CancellationError() }
        if let doc = result as? HumSyncDocument, let revision = doc.historyRevision { lastHistoryRevision = revision }
        return result
    }

    // MARK: Previews

    #if DEBUG
    func setPreviewStatus(_ status: Status, history: Bool, syncedHistory: Bool = false) {
        self.status = status
        historyEnabled = history
        hasSyncedHistory = history || syncedHistory
    }
    #endif
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
