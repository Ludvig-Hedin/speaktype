import UIKit

/// A large glyph on touch-down, replaced by an accent row on hold.
/// The top row must stay inside the extension's bounds.
final class KeyPreview: UIView {
    private var glyphs: [UILabel] = []
    private var current: Int?
    private let bubble = UIView()
    private let cap = UIView()
    private var generation = 0

    func dismiss(after delay: TimeInterval) {
        guard delay > 0 else { removeFromSuperview(); return }
        let press = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == press else { return }
            removeFromSuperview()
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        bubble.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.34, alpha: 1) : .white }
        bubble.layer.cornerRadius = 13
        bubble.layer.cornerCurve = .continuous
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = 0.23
        bubble.layer.shadowRadius = 4
        bubble.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(bubble)
        cap.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.16) }
        cap.layer.cornerRadius = 9
        cap.layer.cornerCurve = .continuous
        insertSubview(cap, belowSubview: bubble)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(label: String, key: CGRect) {
        guard let surface = superview else { return }
        generation &+= 1
        frame = surface.bounds
        cap.frame = key.insetBy(dx: 3, dy: 5.5)
        while glyphs.count > 1 { glyphs.removeLast().removeFromSuperview() }
        current = nil
        let width = max(53, key.width + 16)
        let x = min(max(4, key.midX - width / 2), bounds.width - width - 4)
        bubble.frame = CGRect(x: x, y: max(2, key.minY - 47), width: width, height: 54)
        bubble.layer.shadowPath = UIBezierPath(roundedRect: bubble.bounds, cornerRadius: 13).cgPath
        if let glyph = glyphs.first {
            glyph.text = label
            glyph.frame = bubble.bounds
            glyph.font = .systemFont(ofSize: 33)
            glyph.textColor = .label
            glyph.backgroundColor = .clear
        } else {
            addGlyph(label, frame: bubble.bounds, size: 33)
        }
    }

    func show(options: KeyAlternatives.Row, key: CGRect) {
        for label in glyphs { label.removeFromSuperview() }
        glyphs = []
        bubble.frame = CGRect(x: options.origin - 3, y: max(2, key.minY - 47),
                              width: CGFloat(options.labels.count) * options.width + 6, height: 50)
        bubble.layer.shadowPath = UIBezierPath(roundedRect: bubble.bounds, cornerRadius: 13).cgPath
        for (index, label) in options.labels.enumerated() {
            addGlyph(label, frame: CGRect(x: 4 + CGFloat(index) * options.width, y: 4,
                                          width: options.width - 2, height: 42), size: 24)
        }
        select(options.base)
    }

    private func addGlyph(_ text: String, frame: CGRect, size: CGFloat) {
        let label = UILabel(frame: frame)
        label.text = text
        label.textAlignment = .center
        label.font = .systemFont(ofSize: size)
        label.textColor = .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.layer.cornerRadius = 9
        label.clipsToBounds = true
        bubble.addSubview(label)
        glyphs.append(label)
    }

    func select(_ index: Int) {
        if let current {
            glyphs[current].textColor = .label
            glyphs[current].backgroundColor = .clear
        }
        current = index
        glyphs[index].backgroundColor = .systemBlue
        glyphs[index].textColor = .white
    }
}
