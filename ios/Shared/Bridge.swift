import CoreFoundation
import Foundation
import Security

/// Keep the in-app keyboard previews isolated from the installed keyboard and account.
enum SnapshotMode {
    #if DEBUG
    static let active = ProcessInfo.processInfo.arguments.contains("-uiSnapshots")
    #else
    static let active = false
    #endif
}

/// What the keyboard asks the Hum app to do. The keyboard has no microphone, so the app
/// records and transcribes; the two talk through small files in the shared App Group.
struct DictationRequest: Codable, Equatable {
    enum Action: String, Codable { case start, stop, cancel }
    let id: UUID
    let action: Action
    let sent: Date
}

/// The app's side of the conversation: one live session at a time.
struct DictationStatus: Codable, Equatable {
    enum Phase: String, Codable {
        /// Microphone is on and waiting; the keyboard can start instantly.
        case ready
        case recording
        case transcribing
        /// `text` holds the transcript for `requestID`.
        case finished
        case failed
        /// Microphone is off. The keyboard must open Hum to dictate again.
        case off
    }

    var phase: Phase
    var requestID: UUID?
    var startedAt: Date?
    var text: String?
    var error: String?
    /// The microphone turns itself off after this moment when nobody dictates.
    var expires: Date
    /// The app rewrites this every second while the microphone is on, so a killed app
    /// never leaves a stale "ready" behind.
    var heartbeat: Date

    static let off = DictationStatus(phase: .off, expires: .distantPast, heartbeat: .distantPast)

    var isLive: Bool {
        phase != .off && Date().timeIntervalSince(heartbeat) < 4 && expires > Date()
    }
}

/// The app and the keyboard share a small Keychain group (no App Group needed) and nudge each
/// other with Darwin notifications. Only a keyboard with Full Access can reach the group.
enum Bridge {
    static let accessGroup = "XDBG7P4V96.com.ludvighedin.hum.shared"
    private static let service = "com.ludvighedin.hum.bridge"
    static let requestName = "request"
    static let statusName = "status"
    static let levelName = "level"
    static let keyboardName = "keyboard"
    static let urlScheme = "hum"

    static func send<T: Encodable>(_ value: T, to name: String) throws {
        try store(JSONEncoder().encode(value), name)
        CFNotificationCenterPostNotification(center, notification(name), nil, nil, true)
    }

    /// Saves without waking the other side (the heartbeat).
    static func write<T: Encodable>(_ value: T, to name: String) {
        if let data = try? JSONEncoder().encode(value) { try? store(data, name) }
    }

    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = load(name) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static var status: DictationStatus { read(DictationStatus.self, from: statusName) ?? .off }

    /// Microphone level 0...1, written a few times a second while recording. No notification:
    /// the keyboard polls it only while it draws the level bars.
    static func writeLevel(_ level: Float) {
        var value = level
        try? store(Data(bytes: &value, count: MemoryLayout<Float>.size), levelName)
    }

    static func readLevel() -> Float {
        guard let data = load(levelName), data.count == MemoryLayout<Float>.size else { return 0 }
        return data.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
    }

    /// Link that opens Hum and starts recording for this request.
    static func dictateURL(request: UUID) -> URL {
        URL(string: "\(urlScheme)://dictate?request=\(request.uuidString)")!
    }

    /// Raw bytes in the shared group (the personal word list).
    static func writeData(_ data: Data, to name: String) throws { try store(data, name) }
    static func readData(_ name: String) -> Data? { load(name) }

    // MARK: - Keychain

    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name,
         kSecAttrAccessGroup: accessGroup]
    }

    private static func store(_ data: Data, _ name: String) throws {
        if SnapshotMode.active { throw CocoaError(.fileWriteNoPermission) }
        let status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(name)
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(added)) }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func load(_ name: String) -> Data? {
        if SnapshotMode.active { return nil }
        var lookup = query(name)
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    fileprivate static var center: CFNotificationCenter { CFNotificationCenterGetDarwinNotifyCenter() }

    fileprivate static func notification(_ name: String) -> CFNotificationName {
        CFNotificationName(rawValue: ("com.ludvighedin.hum." + name) as CFString)
    }
}

/// What the keyboard tells the app about itself (written only when it has Full Access,
/// because only then can it reach the shared Keychain group).
struct KeyboardReport: Codable {
    let fullAccess: Bool
    let seen: Date
}

/// Calls `handler` on the main queue when the other process posts `name`.
final class SignalObserver {
    private let name: String
    private let handler: () -> Void

    init(_ name: String, handler: @escaping () -> Void) {
        self.name = name
        self.handler = handler
        CFNotificationCenterAddObserver(
            Bridge.center, Unmanaged.passUnretained(self).toOpaque(),
            { _, pointer, _, _, _ in
                guard let pointer else { return }
                let observer = Unmanaged<SignalObserver>.fromOpaque(pointer).takeUnretainedValue()
                DispatchQueue.main.async { [weak observer] in observer?.handler() }
            }, Bridge.notification(name).rawValue, nil, .deliverImmediately
        )
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            Bridge.center, Unmanaged.passUnretained(self).toOpaque(), Bridge.notification(name), nil
        )
    }
}
