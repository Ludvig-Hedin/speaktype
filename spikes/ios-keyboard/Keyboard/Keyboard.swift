import UIKit

final class Keyboard: UIInputViewController {
    private struct Pending {
        let armID: UUID
        let requestID: UUID
        let documentID: UUID
        var waitingUntil: Date?
        var stopping = false
    }

    private let dictate = UIButton(type: .system)
    private let hint = UILabel()
    private var observer: SignalObserver?
    private var refresh: Timer?
    private var pending: Pending?
    private var error: String?
    private var visible = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textAlignment = .center
        hint.adjustsFontSizeToFitWidth = true
        hint.minimumScaleFactor = 0.8

        dictate.configuration = .filled()
        dictate.accessibilityIdentifier = "spike-dictate"
        dictate.addTarget(self, action: #selector(didTapDictate), for: .touchUpInside)

        let letters = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { letters in
            row(letters.map { character in key(String(character)) { $0.textDocumentProxy.insertText(String(character)) } })
        }
        let globe = UIButton(type: .system)
        globe.configuration = .tinted()
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "Next keyboard"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        globe.isHidden = !needsInputModeSwitchKey

        let space = key("Space") { $0.textDocumentProxy.insertText(" ") }
        let delete = key("Delete") { $0.textDocumentProxy.deleteBackward() }
        let controls = row([globe, space, delete])

        let stack = UIStackView(arrangedSubviews: [hint, dictate] + letters + [controls])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            dictate.heightAnchor.constraint(equalToConstant: 40)
        ])
        for keyRow in letters + [controls] {
            keyRow.heightAnchor.constraint(equalToConstant: 38).isActive = true
        }
        observer = SignalObserver(Bridge.status) { [weak self] in self?.update() }
        update()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        error = nil
        update()
        refresh = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        refresh?.invalidate()
        refresh = nil
        abandon()
    }

    private func row(_ buttons: [UIButton]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: buttons)
        row.distribution = .fillEqually
        row.spacing = 3
        return row
    }

    private func key(_ title: String, action: @escaping (Keyboard) -> Void) -> UIButton {
        let button = UIButton(type: .system, primaryAction: UIAction(title: title) { [weak self] _ in
            guard let self else { return }
            action(self)
        })
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.contentInsets = .zero
        button.configuration = config
        return button
    }

    @objc private func didTapDictate() {
        guard hasFullAccess, let status = Bridge.read(Status.self, from: Bridge.status),
              status.expires > Date() else { return }
        error = nil
        do {
            if let pending, status.phase == .recording, status.requestID == pending.requestID,
               pending.documentID == textDocumentProxy.documentIdentifier, !pending.stopping {
                try Bridge.send(Request(armID: pending.armID, id: pending.requestID, action: .stop),
                                to: Bridge.request)
                self.pending?.stopping = true
                self.pending?.waitingUntil = Date().addingTimeInterval(4)
            } else if pending == nil, status.phase == .ready {
                let id = UUID()
                try Bridge.send(Request(armID: status.armID, id: id, action: .start), to: Bridge.request)
                pending = Pending(armID: status.armID, requestID: id, documentID: textDocumentProxy.documentIdentifier,
                                  waitingUntil: Date().addingTimeInterval(4))
            }
        } catch {
            abandon()
            self.error = "Could not reach Hum Spike."
        }
        update()
    }

    private func abandon() {
        guard let pending else { return }
        self.pending = nil
        // A dropped request may already have reached the recorder. Stop if it did and ignore its reply.
        try? Bridge.send(Request(armID: pending.armID, id: pending.requestID, action: .stop), to: Bridge.request)
    }

    private func update() {
        guard visible else { return }
        guard hasFullAccess else {
            show("Dictate", "Turn on Allow Full Access in Settings.", enabled: false)
            return
        }

        let status = Bridge.read(Status.self, from: Bridge.status)
        if let pending, textDocumentProxy.documentIdentifier != pending.documentID {
            abandon()
            error = "Text field changed. Open Hum Spike again."
        }
        if let pending, let status, status.armID == pending.armID, status.requestID == pending.requestID {
            if status.phase == .finished, pending.stopping, let text = status.text {
                self.pending = nil
                textDocumentProxy.insertText(text)
                show("Dictate", "Inserted. Microphone off.", enabled: false)
                error = "Inserted. Microphone off."
                return
            }
            if status.phase == .recording, !pending.stopping, status.expires > Date() {
                self.pending?.waitingUntil = nil
                show("Stop dictation", "Recording in Hum Spike.", enabled: true)
                return
            }
        }

        if let pending {
            let sessionChanged = status?.armID != pending.armID || status?.phase == .ended
            let sessionExpired = (status?.expires ?? .distantPast) <= Date()
            let replyTimedOut = (pending.waitingUntil ?? .distantFuture) <= Date()
            if sessionChanged || sessionExpired || replyTimedOut {
                abandon()
                error = "Session ended or unreachable. Open Hum Spike to arm again."
            } else {
                show(pending.stopping ? "Stopping…" : "Starting…", "Waiting for Hum Spike.", enabled: false)
                return
            }
        }

        let ready = status?.phase == .ready && (status?.expires ?? .distantPast) > Date()
        show("Dictate", ready ? "Hum Spike microphone is on." : error ?? "Open Hum Spike to arm the microphone.",
             enabled: ready)
    }

    private func show(_ title: String, _ detail: String, enabled: Bool) {
        dictate.configuration?.title = title
        dictate.isEnabled = enabled
        hint.text = detail
    }
}
