import Combine
import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private(set) lazy var model = KeyboardModel(controller: self)
    private(set) lazy var typing = Typing(controller: self)
    private let metrics = KeyboardMetrics()
    private var host: UIHostingController<KeyboardView>?
    private var height: NSLayoutConstraint?
    private var watchHeight: AnyCancellable?

    override func loadView() {
        // Its own input view, so the keys play Apple's key click.
        view = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: KeyboardView(model: model, typing: typing, metrics: metrics))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let height = view.heightAnchor.constraint(equalToConstant: metrics.height(strip: hasStrip))
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        self.host = host
        self.height = height
        // The strip above the keys comes and goes; the keyboard grows only while it shows.
        watchHeight = Publishers.MergeMany([
            model.$mode.map { _ in () }.eraseToAnyPublisher(),
            model.$waitingText.map { _ in () }.eraseToAnyPublisher(),
            typing.$panel.map { _ in () }.eraseToAnyPublisher(),
            typing.$showPredictions.map { _ in () }.eraseToAnyPublisher(),
            metrics.$rowHeight.map { _ in () }.eraseToAnyPublisher()
        ]).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateHeight() }
    }

    private var hasStrip: Bool {
        model.hasStrip || (!model.showsPanel && (typing.panel != nil || typing.showPredictions))
    }

    private func updateHeight() {
        let wanted = metrics.height(strip: hasStrip)
        guard let height, height.constant != wanted else { return }
        height.constant = wanted
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !SnapshotMode.active else { return }
        model.disappear()
        model.appear()
        matchField()
        requestSupplementaryLexicon { [weak self] lexicon in
            let entries = lexicon.entries.map { ($0.userInput, $0.documentText) }
            Task { @MainActor in self?.typing.corrector.use(shortcutsAndNames: entries) }
        }
        typing.corrector.load(fullAccess: { [weak self] in self?.hasFullAccess == true }) { [weak self] in
            self?.typing.refreshSuggestions(force: true)
        }
        typing.updateAutoCapital()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !SnapshotMode.active else { return }
        // iOS holds back touches near the screen's edges for its own gestures, which makes
        // q, a, å and ä feel slow or miss. A keyboard needs them at once.
        for gesture in view.window?.gestureRecognizers ?? [] {
            gesture.delaysTouchesBegan = false
            gesture.cancelsTouchesInView = false
        }
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        // Coming from another keyboard, iOS fills in the field's details a moment late.
        matchField()
        typing.hostChanged()
        settle?.cancel()
        settle = Task { [weak self] in
            // Usually a moment, but close to a second when the keyboard has just started.
            for pause in [250, 750] {
                try? await Task.sleep(for: .milliseconds(pause))
                guard let self, !Task.isCancelled else { return }
                matchField()
                typing.hostChanged()
            }
            // The first look at the emoji should be as quick as the second.
            await Task.detached(priority: .utility) { EmojiPanel.warmUp() }.value
        }
    }

    private var settle: Task<Void, Never>?

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.left, .right, .bottom] }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        metrics.fit(width: view.bounds.width)
    }

    /// Follows the field: its colours and its return key.
    private func matchField() {
        let style: UIUserInterfaceStyle
        switch textDocumentProxy.keyboardAppearance ?? .default {
        case .dark: style = .dark
        case .light: style = .light
        default: style = .unspecified
        }
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
        typing.fieldChanged()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        matchField()
        typing.corrector.cursorMoved(in: textDocumentProxy)
        typing.hostChanged()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        typing.corrector.cursorMoved(in: textDocumentProxy)
        typing.hostChanged()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        settle?.cancel()
        guard !SnapshotMode.active else { return }
        model.disappear()
        typing.endEditing()
    }

    /// Keyboards can't call `UIApplication.open`; the app object in the responder chain can.
    /// `completion` reports whether iOS actually opened the link.
    @discardableResult
    func openHostApp(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication, application.responds(to: selector) {
                typealias Open = @convention(c) (
                    AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?
                ) -> Void
                let open = unsafeBitCast(application.method(for: selector), to: Open.self)
                open(application, selector, url as NSURL, NSDictionary()) { opened in
                    DispatchQueue.main.async { MainActor.assumeIsolated { completion(opened) } }
                }
                return true
            }
            responder = current.next
        }
        completion(false)
        return false
    }
}
