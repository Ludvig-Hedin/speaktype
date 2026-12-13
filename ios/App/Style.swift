import CoreText
import SwiftUI
import UIKit

/// Hum's look on the iPhone: the Mac app's tokens (white page, grey box with white rows,
/// ink buttons, blue only for things that are on), Inter and Geist Mono.
enum Hum {
    static let page = dynamic(0xFFFFFF, 0x121212)
    static let box = dynamic(0xF5F5F5, 0x242424)
    static let row = dynamic(0xFFFFFF, 0x2F2F2F)
    static let ink = dynamic(0x0A0A0A, 0xFDFDFD)
    static let onInk = dynamic(0xFFFFFF, 0x0A0A0A)
    static let ink2 = dynamic(0x737373, 0xA3A3A3)
    static let ink3 = dynamic(0x8A8A8A, 0x8A8A8A)
    static let hairline = dynamic(0x0A0A0A, 0xFFFFFF, 0.08, 0.08)
    static let plate = dynamic(0x0A0A0A, 0xFFFFFF, 0.05, 0.08)
    static let platePressed = dynamic(0x0A0A0A, 0xFFFFFF, 0.1, 0.14)
    static let blue = dynamic(0x0070EB, 0x2E8BFF)
    static let red = dynamic(0xD92D20, 0xFF6B5E)
    static let redSoft = dynamic(0xFBECEB, 0x331512)
    static let green = dynamic(0x1E802C, 0x40AE83)
    static let warnSoft = dynamic(0xFDF4CC, 0x2D2208)
    static let warn = dynamic(0x8A5D00, 0xD6A234)

    static let animation = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.2)

    private static func dynamic(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1) -> Color {
        func make(_ hex: UInt32, _ alpha: CGFloat) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? make(dark, darkAlpha) : make(light, lightAlpha) })
    }

    static func uiColor(_ color: Color) -> UIColor { UIColor(color) }
}

// MARK: - Type

enum HumFonts {
    static func register() {
        for name in ["InterVariable", "GeistMono-Variable"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    static func uiFont(_ family: String, _ size: CGFloat, _ weight: CGFloat) -> UIFont {
        let wght = 0x7767_6874
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: family,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        if font.familyName == family { return font }
        return .systemFont(ofSize: size, weight: weight >= 550 ? .semibold : weight >= 480 ? .medium : .regular)
    }
}

extension Font {
    /// Inter at an exact weight: 450 text, 500 labels, 550 titles. Scales with Dynamic Type.
    static func inter(_ size: CGFloat, _ weight: CGFloat = 450, relativeTo style: Font.TextStyle = .body) -> Font {
        let base = HumFonts.uiFont("Inter Variable", size, weight)
        return Font(UIFontMetrics(forTextStyle: style.uiKit).scaledFont(for: base))
    }

    /// Geist Mono in small capitals, for section labels and durations (as on the Mac).
    static func mono(_ size: CGFloat, _ weight: CGFloat = 450) -> Font {
        Font(HumFonts.uiFont("Geist Mono", size, weight))
    }

    static var humTitle: Font { .inter(28, 550, relativeTo: .largeTitle) }
    static var humHeading: Font { .inter(20, 550, relativeTo: .title3) }
    static var humBody: Font { .inter(16) }
    static var humLabel: Font { .inter(16, 500) }
    static var humSmall: Font { .inter(14, relativeTo: .subheadline) }
    static var humMeta: Font { .inter(13, relativeTo: .footnote) }
}

private extension Font.TextStyle {
    var uiKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: return .largeTitle
        case .title, .title2, .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .footnote: return .footnote
        case .caption, .caption2: return .caption1
        default: return .body
        }
    }
}

// MARK: - The box

/// A grey frame holding one white panel; rows go inside, split by `RowDivider`.
struct Box<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let title { SectionLabel(title).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8) }
                VStack(spacing: 0) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Hum.row, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 0.5)
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 1, y: 0.66)
            }
            .padding(4)
            .background(Hum.box, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let footer {
                Text(footer).font(.humMeta).foregroundStyle(Hum.ink2)
                    .padding(.horizontal, 12).padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Hum's small mono capitals ("TODAY", "SETUP"), the Mac's section label.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.mono(11, 500))
            .tracking(0.6)
            .foregroundStyle(Hum.ink2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct RowDivider: View {
    var inset: CGFloat = 16
    var body: some View { Rectangle().fill(Hum.hairline).frame(height: 1).padding(.leading, inset) }
}

/// A setting row: label left (optional second line), control right.
struct SettingRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.humBody).foregroundStyle(Hum.ink)
                if let subtitle {
                    Text(subtitle).font(.humMeta).foregroundStyle(Hum.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minHeight: 52)
    }
}

/// A row that opens something: title, optional value, chevron.
struct NavRow: View {
    let title: String
    var value: String?
    var icon: String?

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Hum.ink2).frame(width: 22)
            }
            Text(title).font(.humBody).foregroundStyle(Hum.ink)
            Spacer(minLength: 8)
            if let value { Text(value).font(.humBody).foregroundStyle(Hum.ink2).lineLimit(1) }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hum.ink3)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

// MARK: - Buttons

/// Hum's buttons: ink for the main action, soft grey for the rest, soft red for deleting.
struct HumButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }
    var kind: Kind = .secondary
    var height: CGFloat = 44
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color
        let ink: Color
        switch kind {
        case .primary: (fill, ink) = (Hum.ink, Hum.onInk)
        case .secondary: (fill, ink) = (configuration.isPressed ? Hum.platePressed : Hum.plate, Hum.ink)
        case .danger: (fill, ink) = (Hum.redSoft, Hum.red)
        }
        return configuration.label
            .font(.inter(16, 500))
            .foregroundStyle(ink)
            .padding(.horizontal, 18)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: height)
            .background(fill, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed && kind == .primary ? 0.85 : 1) : 0.4)
            .offset(y: configuration.isPressed ? 1 : 0)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == HumButtonStyle {
    static var humPrimary: HumButtonStyle { HumButtonStyle(kind: .primary) }
    static var humSecondary: HumButtonStyle { HumButtonStyle(kind: .secondary) }
    static var humDanger: HumButtonStyle { HumButtonStyle(kind: .danger) }
}

/// The page every tab sits on: white, large title, content in a column.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Hum.page.ignoresSafeArea())
        .navigationTitle(title)
        .toolbarBackground(Hum.page, for: .navigationBar)
    }
}

/// Empty states: icon, one title, one line, optional action.
struct EmptyState: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Hum.ink2)
                .frame(width: 44, height: 44).background(Hum.box, in: RoundedRectangle(cornerRadius: 12))
            Text(title).font(.humLabel).foregroundStyle(Hum.ink)
            Text(message).font(.humSmall).foregroundStyle(Hum.ink2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }
}

/// A soft tinted notice with an icon.
struct Notice: View {
    enum Tone { case info, warning, error }
    let text: String
    var tone: Tone = .info

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: tone == .info ? "info.circle" : "exclamationmark.triangle")
                .font(.system(size: 15))
            Text(text).font(.humSmall).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tone == .error ? Hum.red : tone == .warning ? Hum.warn : Hum.ink)
        .padding(12)
        .background(tone == .error ? Hum.redSoft : tone == .warning ? Hum.warnSoft : Hum.box,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
