import CoreFoundation
import Foundation

struct Request: Codable {
    enum Action: String, Codable { case start, stop }
    let armID: UUID
    let id: UUID
    let action: Action
}

struct Status: Codable {
    enum Phase: String, Codable { case ready, recording, finished, ended }
    let armID: UUID
    let phase: Phase
    let expires: Date
    var requestID: UUID? = nil
    var text: String? = nil
}

enum Bridge {
    static let group = "group.com.ludvighedin.hum.keyboardspike"
    static let request = "request"
    static let status = "status"

    private static func url(_ name: String) throws -> URL {
        guard let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return directory.appendingPathComponent(name + ".json")
    }

    static func send<T: Encodable>(_ value: T, to name: String) throws {
        try JSONEncoder().encode(value).write(to: url(name), options: .atomic)
        CFNotificationCenterPostNotification(center, notification(name), nil, nil, true)
    }

    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(contentsOf: url(name)))
    }

    fileprivate static var center: CFNotificationCenter { CFNotificationCenterGetDarwinNotifyCenter() }

    fileprivate static func notification(_ name: String) -> CFNotificationName {
        CFNotificationName(rawValue: (group + "." + name) as CFString)
    }
}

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
