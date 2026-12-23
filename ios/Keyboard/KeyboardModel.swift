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
    @Published private(set) var micIsLive = false
    /// A finished dictation nobody typed yet (stopped from the app, or the field closed).
    @Published private(set) var waitingText: String?

    private weak var controller: KeyboardViewController?
    private var observer: SignalObserver?
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var idleCheck: Task<Void, Never>?
    private var lastStatus: DictationStatus?
    private var flash: Task<Void, Never>?
    private var waitingID: UUID?
    /// Dictations this keyboard watched while recording, with the text field it was in. Only
    /// those are typed in automatically, and only into that same field, so a result never
    /// lands in a field you opened afterwards (it is offered there instead).
    private var watched: [UUID: UUID?] = [:]
    private var currentDocument: UUID? { controller?.textDocumentProxy.documentIdentifier }

    private func watch(_ id: UUID) {
        if watched[id] == nil { watched[id] = currentDocument }
    }

    private func isWatchedHere(_ id: UUID) -> Bool {
        guard let document = watched[id] else { return false }
        return document == currentDocument
    }
    private let defaults = UserDefaults.standard
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    var hasFullAccess: Bool {
        #if DEBUG
        if let previewFullAccess { return previewFullAccess }
        #endif
        return controller?.hasFullAccess ?? false
    }

    #if DEBUG
    /// Screenshots of the keyboard inside the app.
    var previewFullAccess: Bool?
    func setPreview(_ mode: Mode, micLive: Bool) {
        previewFullAccess = true
        self.mode = mode
        micIsLive = micLive
    }
    #endif
    var showsGlobe: Bool { controller?.needsInputModeSwitchKey ?? true }

    // MARK: - Lifecycle

    func appear() {
        if hasFullAccess {
            Task.detached(priority: .utility) {
                try? Bridge.send(KeyboardReport(fullAccess: true, seen: Date()), to: Bridge.keyboardName)
            }
        }
        observer = SignalObserver(Bridge.statusName) { [weak self] in self?.refresh() }
        refresh()
        // refresh() may keep the current mode without calling set(); the timer must run anyway.
        if case .recording = mode { schedule(0.1) } else { schedule(0.5) }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
        timerInterval = 0
        observer = nil
        watched = [:]
        flash?.cancel()
        if mode == .inserted { mode = .idle }
    }

    /// Fast while recording (level bars), slow otherwise (heartbeat and expiry only).
    private func schedule(_ interval: TimeInterval) {
        guard interval != timerInterval else { return }
        timer?.invalidate()
        timerInterval = interval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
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
            _ = controller?.openHostApp(URL(string: "\(Bridge.urlScheme)://setup")!) { _ in }
            return
        }
        switch mode {
        case .recording:
            if let id = pending { send(.stop, id) }
        case .opening, .starting, .transcribing:
            return
        default:
            let id = UUID()
            pending = id
            watch(id)
            // Written first in both cases: the app only records for a request it can find here.
            guard send(.start, id) else { return }
            if Bridge.status.isLive {
                set(.starting)
            } else {
                set(.opening)
                controller?.openHostApp(Bridge.dictateURL(request: id)) { [weak self] opened in
                    guard !opened, let self, self.pending == id else { return }
                    self.pending = nil
                    self.show(.failed("Open the Hum app to turn on the microphone."))
                }
            }
        }
    }

    func cancelTapped() {
        if let id = pending { send(.cancel, id) }
        pending = nil
        set(.idle)
    }

    func insertWaiting() {
        guard let text = waitingText, let id = waitingID else { return }
        type(text)
        consume(id)
        waitingText = nil
        waitingID = nil
    }

    func dismissWaiting() {
        if let id = waitingID { consume(id) }
        waitingText = nil
        waitingID = nil
    }

    func space() { controller?.textDocumentProxy.insertText(" ") }
    func newline() { controller?.textDocumentProxy.insertText("\n") }
    func delete() { controller?.textDocumentProxy.deleteBackward() }
    func showReactions(completion: @escaping @MainActor (Bool) -> Void) {
        guard let controller, let url = URL(string: "\(Bridge.urlScheme)://reactions") else {
            completion(false)
            return
        }
        controller.openHostApp(url, completion: completion)
    }

    func nextKeyboard() { controller?.advanceToNextInputMode() }
    func keyboardList(from view: UIView, with event: UIEvent) { controller?.handleInputModeList(from: view, with: event) }

    @discardableResult
    private func send(_ action: DictationRequest.Action, _ id: UUID) -> Bool {
        sentAt = Date()
        do {
            try Bridge.send(DictationRequest(id: id, action: action, sent: Date()), to: Bridge.requestName)
            return true
        } catch {
            pending = nil
            show(.failed("Couldn't reach Hum. Open the app once."))
            return false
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
        if case .recording = mode {
            let new = Bridge.readLevel()
            if abs(new - level) > 0.01 { level = new }
        } else if level != 0 {
            level = 0
        }
        // Idle: Hum tells the keyboard about news, so this only notices that the microphone
        // turned off. Read it away from the main thread, which belongs to typing.
        if mode == .idle, pending == nil, waitingText == nil {
            guard idleCheck == nil else { return }
            idleCheck = Task { [weak self] in
                let status = await Task.detached(priority: .utility) { Bridge.status }.value
                guard let self else { return }
                idleCheck = nil
                // The heartbeat alone is not news.
                if status.isLive != micIsLive || status.phase != lastStatus?.phase || status.requestID != lastStatus?.requestID { refresh() }
            }
            return
        }
        refresh()
    }

    private func set(_ new: Mode) {
        if mode != new { mode = new }
        if case .recording = new { schedule(0.1) } else { schedule(0.5) }
    }

    func refresh() {
        #if DEBUG
        if previewFullAccess != nil { return }
        #endif
        guard hasFullAccess else {
            set(.needsAccess)
            return
        }
        let status = Bridge.status
        lastStatus = status
        let live = status.isLive
        if micIsLive != live { micIsLive = live }

        // A dictation started elsewhere (the Hum app, or an earlier keyboard): take it over,
        // so this keyboard can always stop what is recording.
        if pending == nil, live, let id = status.requestID,
           status.phase == .recording || status.phase == .transcribing {
            pending = id
            sentAt = Date()
        }

        if let id = pending, status.requestID == id {
            switch status.phase {
            case .recording:
                watch(id)
                if mode == .opening || mode == .starting { haptic.impactOccurred(intensity: 0.7) }
                if case .recording = mode {} else { set(.recording(since: status.startedAt ?? Date())) }
                return
            case .transcribing:
                // Not watched here: a keyboard that only saw the transcribing step (another
                // field) offers the text instead of typing it.
                // Hum was suspended mid-upload: stop waiting here. The text is offered when it lands.
                if !live, Date().timeIntervalSince(status.heartbeat) > 90 {
                    pending = nil
                    set(.idle)
                    return
                }
                set(.transcribing)
                return
            case .finished:
                pending = nil
                if isWatchedHere(id), !isConsumed(id), let text = status.text {
                    consume(id)
                    type(text)
                    show(.inserted)
                    return
                }
                set(.idle)
            case .failed:
                pending = nil
                consume(id)
                show(.failed(status.error ?? "Something went wrong. Try again."))
                return
            case .ready, .off:
                pending = nil
                set(.idle)
            }
        } else if pending != nil {
            let waited = Date().timeIntervalSince(sentAt ?? .distantPast)
            let waiting = mode == .opening || mode == .starting
            if waiting && (mode == .starting ? waited < 4 : waited < 30) { return }
            // Nobody answered, or the dictation was cancelled from the app. A recording that
            // starts later is still taken over above.
            pending = nil
            if waiting {
                show(.failed("Hum didn't answer. Tap to try again."))
                return
            }
            set(.idle)
        }

        if status.phase == .finished, let id = status.requestID, !isConsumed(id), let text = status.text,
           Date().timeIntervalSince(status.heartbeat) < 120 {
            if waitingText != text { waitingText = text }
            waitingID = id
        } else if waitingText != nil {
            waitingText = nil
            waitingID = nil
        }
        switch mode {
        case .inserted, .failed: break
        default: set(.idle)
        }
    }

    private func show(_ transient: Mode) {
        set(transient)
        flash?.cancel()
        flash = Task { [weak self] in
            try? await Task.sleep(for: .seconds(transient == .inserted ? 1.2 : 3))
            guard !Task.isCancelled, let self, self.mode == transient else { return }
            self.set(.idle)
        }
    }
}
