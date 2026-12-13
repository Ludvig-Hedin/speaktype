import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private(set) lazy var model = KeyboardModel(controller: self)
    private(set) lazy var typing = Typing(controller: self)
    private var host: UIHostingController<KeyboardView>?

    override func loadView() {
        // Its own input view, so the keys play Apple's key click.
        view = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: KeyboardView(model: model, typing: typing))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardView.height)
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        self.host = host
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.disappear()
        model.appear()
        typing.updateAutoCapital()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        typing.updateAutoCapital()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        typing.updateAutoCapital()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.disappear()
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
