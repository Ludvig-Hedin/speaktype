import SwiftUI
import UIKit

/// The keyboard's view of a dictation. The Hum app owns the microphone; this side only sends
/// start/stop, watches the shared status and types the result into the field.
@MainActor
final class KeyboardModel: ObservableObject {
    enum Mode: Equatable {
        case needsAccess
        case idle
        case opening
        case starting
        case recording(since: Date)
        case transcribing
        case inserted
        case failed(String)
    }

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var level: Float = 0
    /// A finished dictation nobody typed yet (stopped from the app, or the field closed).
    @Published private(set) var waitingText: String?

    private weak var controller: KeyboardViewController?
    private var observer: SignalObserver?
    private var timer: Timer?
    private var flash: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    var hasFullAccess: Bool { controller?.hasFullAccess ?? false }
    var showsGlobe: Bool { controller?.needsInputModeSwitchKey ?? true }

    // MARK: - Lifecycle

    func appear() {
        if hasFullAccess {
            try? Bridge.send(KeyboardReport(fullAccess: true, seen: Date()), to: Bridge.keyboardName)
        }
        observer = SignalObserver(Bridge.statusName) { [weak self] in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        refresh()
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
        observer = nil
    }

    // MARK: - Persisted pending request (the keyboard is rebuilt when you switch apps)

    private var pending: UUID? {
        get { defaults.string(forKey: "pendingRequest").flatMap(UUID.init) }
        set { defaults.set(newValue?.uuidString, forKey: "pendingRequest") }
    }

    /// When the last request went out; kept with the request so a rebuilt keyboard can wait.
    private var sentAt: Date? {
        get { defaults.object(forKey: "pendingSentAt") as? Date }
        set { defaults.set(newValue, forKey: "pendingSentAt") }
    }

    private var consumed: [String] {
        get { defaults.stringArray(forKey: "consumedRequests") ?? [] }
        set { defaults.set(Array(newValue.suffix(20)), forKey: "consumedRequests") }
    }

    private func consume(_ id: UUID) { consumed.append(id.uuidString) }
    private func isConsumed(_ id: UUID?) -> Bool { id.map { consumed.contains($0.uuidString) } ?? true }

    // MARK: - Actions

    func micTapped() {
        haptic.impactOccurred()
        guard hasFullAccess else {
            openHum(UUID(), record: false)
            return
        }
        switch mode {
        case .recording:
            guard let id = pending else { return }
            send(.stop, id)
        case .opening, .starting, .transcribing:
            return
        default:
            let id = UUID()
            pending = id
            if Bridge.status.isLive {
                send(.start, id)
                mode = .starting
            } else {
                openHum(id, record: true)
            }
        }
    }

    func cancelTapped() {
        if let id = pending { send(.cancel, id) }
        pending = nil
        mode = .idle
    }

    func insertWaiting() {
        let status = Bridge.status
        guard let text = waitingText, let id = status.requestID else { return }
        type(text)
        consume(id)
        waitingText = nil
    }

    func dismissWaiting() {
        if let id = Bridge.status.requestID { consume(id) }
        waitingText = nil
    }

    func space() { controller?.textDocumentProxy.insertText(" ") }
    func newline() { controller?.textDocumentProxy.insertText("\n") }
    func delete() { controller?.textDocumentProxy.deleteBackward() }
    func nextKeyboard() { controller?.advanceToNextInputMode() }

    private func openHum(_ id: UUID, record: Bool) {
        let url = record ? Bridge.dictateURL(request: id) : URL(string: "\(Bridge.urlScheme)://setup")!
        sentAt = Date()
        if controller?.openHostApp(url) == true {
            mode = record ? .opening : mode
        } else {
            pending = nil
            show(.failed("Open the Hum app to turn on the microphone."))
        }
    }

    private func send(_ action: DictationRequest.Action, _ id: UUID) {
        sentAt = Date()
        do {
            try Bridge.send(DictationRequest(id: id, action: action, sent: Date()), to: Bridge.requestName)
        } catch {
            pending = nil
            show(.failed("Couldn't reach Hum. Open the app once."))
        }
    }

    private func type(_ text: String) {
        guard let proxy = controller?.textDocumentProxy else { return }
        let insertion = TextJoin.insertion(for: text, before: proxy.documentContextBeforeInput)
        guard !insertion.isEmpty else { return }
        proxy.insertText(insertion)
    }

    // MARK: - Status

    private func tick() {
        if case .recording = mode { level = Bridge.readLevel() } else if level != 0 { level = 0 }
        refresh()
    }

    func refresh() {
        guard hasFullAccess else {
            mode = .needsAccess
            return
        }
        let status = Bridge.status

        if let id = pending, status.requestID == id {
            switch status.phase {
            case .recording:
                if mode == .opening || mode == .starting { haptic.impactOccurred(intensity: 0.7) }
                if case .recording = mode {} else { mode = .recording(since: status.startedAt ?? Date()) }
                return
            case .transcribing:
                mode = .transcribing
                return
            case .finished:
                pending = nil
                consume(id)
                if let text = status.text { type(text) }
                show(.inserted)
                return
            case .failed:
                pending = nil
                show(.failed(status.error ?? "Something went wrong. Try again."))
                return
            case .ready, .off:
                // Cancelled from the app, or the app went away.
                pending = nil
                mode = .idle
            }
        }

        if pending != nil {
            // Opening Hum or waiting for it to answer.
            let waited = Date().timeIntervalSince(sentAt ?? .distantPast)
            if mode == .starting && waited > 4 || mode == .opening && waited > 30 {
                pending = nil
                show(.failed("Hum didn't answer. Tap to try again."))
            } else if mode != .opening && mode != .starting {
                // A request from an earlier keyboard that never got an answer.
                if waited > 30 || !status.isLive { pending = nil; mode = .idle } else { mode = .starting }
            }
            return
        }

        if status.phase == .finished, !isConsumed(status.requestID), let text = status.text,
           Date().timeIntervalSince(status.heartbeat) < 120 {
            waitingText = text
        } else {
            waitingText = nil
        }
        switch mode {
        case .inserted, .failed: break
        default: mode = .idle
        }
    }

    private func show(_ transient: Mode) {
        mode = transient
        flash?.cancel()
        flash = Task { [weak self] in
            try? await Task.sleep(for: .seconds(transient == .inserted ? 1.2 : 3))
            guard !Task.isCancelled, let self, self.mode == transient else { return }
            self.mode = .idle
        }
    }

    var micIsLive: Bool { Bridge.status.isLive }
}
