import AppKit
import SwiftUI

// MARK: - SpeakType Design System
//
// Visual direction (2026 refresh): monochrome + liquid glass.
// — Lavender/purple tints removed; selection uses neutral grays so the UI reads “tool”, not “AI demo”.
// — Cards stack `.ultraThinMaterial` with a light surface tint + soft stroke for depth (Apple glass).
// — Spacing follows 4/8pt; corners are continuous and larger for a calmer, product-native feel.

extension Color {

    // MARK: - Core Palette

    /// Warm cream background (like Flow)
    static let cream = Color(hex: "FAF9F7")
    static let creamWarm = Color(hex: "F8F6F3")

    /// Dark theme
    static let ink = Color(hex: "1A1A1A")
    static let inkLight = Color(hex: "252525")
    static let inkSurface = Color(hex: "2F2F2F")

    /// Legacy names kept for call sites; values are neutral (no purple).
    static let lavender = Color(hex: "ECECEE")
    static let lavenderDark = Color(hex: "3A3A3C")

    // MARK: - Semantic Colors

    // Apple neutral system grays (iOS/macOS): cool, not warm. Dark uses secondary/tertiary
    // system-background steps so cards read as elevated over the window.
    static let bgApp = Color(
        nsColor: NSColor(
            name: "bgApp",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "121212")  // iOS systemBackground (dark)
                    : NSColor(hex: "F5F5F5")  // apple.com section gray
            }))

    static let bgContent = Color(
        nsColor: NSColor(
            name: "bgContent",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "1B1B1B")
                    : NSColor(hex: "FFFFFF")
            }))

    static let bgSidebar = Color(
        nsColor: NSColor(
            name: "bgSidebar",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "121212")
                    : NSColor(hex: "F5F5F5")  // cool gray, distinct from white content
            }))

    static let bgSurface = Color(
        nsColor: NSColor(
            name: "bgSurface",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "242424")
                    : NSColor(hex: "FFFFFF")
            }))

    static let bgCard = Color(
        nsColor: NSColor(
            name: "bgCard",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "242424")  // iOS secondarySystemBackground (dark)
                    : NSColor(hex: "FFFFFF")
            }))

    static let bgHover = Color(
        nsColor: NSColor(
            name: "bgHover",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "262626")
                    : NSColor(hex: "F0F0F0")
            }))

    static let bgSelected = Color(
        nsColor: NSColor(
            name: "bgSelected",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "2E2E2E")  // systemGray4 (dark)
                    : NSColor(hex: "E9E9E9")  // systemGray5 (light)
            }))

    /// Selected segment inside a `bgHover` track (Hold/Toggle, Week/Month/Year).
    static let segmentSelected = Color(
        nsColor: NSColor(
            name: "segmentSelected",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "3A3A3A")  // systemGray3 (dark)
                    : NSColor(hex: "FFFFFF")
            }))

    // MARK: - Borders

    static let border = Color(
        nsColor: NSColor(
            name: "border",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "2C2C2C")  // iOS opaqueSeparator (dark)
                    : NSColor(hex: "E5E5E5")  // apple.com hairline
            }))

    static let borderSubtle = Color(
        nsColor: NSColor(
            name: "borderSubtle",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "242424")
                    : NSColor(hex: "EEEEEE")
            }))

    static let borderCard = Color(
        nsColor: NSColor(
            name: "borderCard",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "2C2C2C")
                    : NSColor(hex: "EEEEEE")
            }))

    /// Focus / emphasis ring — neutral graphite, not purple.
    static let borderActive = Color(hex: "48484A")

    // MARK: - Text

    static let textPrimary = Color(
        nsColor: NSColor(
            name: "textPrimary",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "FDFDFD")
                    : NSColor(hex: "0A0A0A")  // Apple warm near-black (not pure black)
            }))

    static let textSecondary = Color(
        nsColor: NSColor(
            name: "textSecondary",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "A3A3A3")
                    : NSColor(hex: "737373")
            }))

    static let textMuted = Color(
        nsColor: NSColor(
            name: "textMuted",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "7E7E7E")
                    : NSColor(hex: "A3A3A3")
            }))

    static let textDisabled = Color(
        nsColor: NSColor(
            name: "textDisabled",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "4D4D4D")
                    : NSColor(hex: "D4D4D4")
            }))

    // MARK: - Sidebar

    static let sidebarItem = Color(
        nsColor: NSColor(
            name: "sidebarItem",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "A3A3A3")
                    : NSColor(hex: "737373")
            }))

    static let sidebarItemHoverBg = Color(
        nsColor: NSColor(
            name: "sidebarItemHoverBg",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "202020")
                    : NSColor(hex: "EEEEEE")
            }))

    // MARK: - Accents

    static let accentPrimary = Color(
        nsColor: NSColor(
            name: "accentPrimary",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "FDFDFD")  // White in Dark Mode for high contrast
                    : NSColor(hex: "0A0A0A")  // Black in Light Mode
            }))
    static let accentSuccess = Color(hex: "00C950")
    static let accentWarning = Color(hex: "FF6900")
    static let accentError = Color(hex: "EF4444")
    /// The one accent. E&W style has no blue: it is the ink colour (near-black on light,
    /// near-white on dark). Text on it uses `onAccent`. Name kept for call sites.
    static let accentBlue = Color(
        nsColor: NSColor(
            name: "accentBlue",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "FDFDFD")  // systemBlue (dark)
                    : NSColor(hex: "0A0A0A")  // systemBlue (light)
            }))

    /// Text and icons on an `accentBlue` / `accentPrimary` fill.
    static let onAccent = Color(
        nsColor: NSColor(
            name: "onAccent",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "0A0A0A")
                    : NSColor(hex: "FFFFFF")
            }))

    /// Native control tint (switches, radios, progress). Dark mode uses a mid grey so the
    /// white switch knob stays visible.
    static let controlTint = Color(
        nsColor: NSColor(
            name: "controlTint",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "8C8C8C")
                    : NSColor(hex: "0A0A0A")
            }))

    /// Soft group fill behind rows ("the box"): Figma gray-100 / white 4%.
    static let groupFill = Color(
        nsColor: NSColor(
            name: "groupFill",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "262626")
                    : NSColor(hex: "F5F5F5")
            }))

    /// A row inside a group: white chip on light, one step up on dark.
    static let rowFill = Color(
        nsColor: NSColor(
            name: "rowFill",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "313131")
                    : NSColor(hex: "FFFFFF")
            }))

    // Chart colors
    static let chartRed = Color(hex: "A62D35")
    static let chartBlue = Color(hex: "2D5DA6")
    static let chartGreen = Color(hex: "22C55E")

    // Legacy (formerly navy — now neutral for charts/dividers)
    static let navyInk = Color(hex: "3A3A3C")
    static let navyLight = Color(hex: "545456")
    static let navyMuted = Color(hex: "6B6B6B")
    static let charcoal = Color(hex: "1A1A1A")
    static let charcoalLight = Color(hex: "252525")
    static let charcoalSurface = Color(hex: "2F2F2F")
    static let accentWarm = Color(hex: "F59E0B")
    static let accentCool = Color(hex: "3B82F6")
    static let accentRed = Color(hex: "EF4444")
    static let accentRedSoft = Color(hex: "EF4444").opacity(0.1)
    static let accentBlueSoft = Color(hex: "3B82F6").opacity(0.1)

    // MARK: - Buttons

    static let btnPrimaryBg = Color(hex: "1A1A1A")
    static let btnPrimaryFg = Color(hex: "FFFFFF")

    static let btnSecondaryBg = Color(
        nsColor: NSColor(
            name: "btnSecondaryBg",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "262626")
                    : NSColor(hex: "F0F0F0")
            }))

    static let btnSecondaryHover = Color(
        nsColor: NSColor(
            name: "btnSecondaryHover",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "2E2E2E")
                    : NSColor(hex: "E9E9E9")
            }))

    // MARK: - Badges

    static let badgeVoiceBg = Color(hex: "22C55E").opacity(0.12)
    static let badgeVoiceText = Color(hex: "22C55E")
    static let badgeMusicBg = Color(hex: "3B82F6").opacity(0.12)
    static let badgeMusicText = Color(hex: "3B82F6")
    static let badgeMutedBg = Color(hex: "9A9A9A").opacity(0.12)
    static let badgeMutedText = Color(hex: "9A9A9A")

    // No gradients (single-stop kept for call-site compatibility)
    static let gradientPrimary = LinearGradient(
        colors: [Color(hex: "1A1A1A")], startPoint: .leading, endPoint: .trailing)
    static let gradientButton = LinearGradient(
        colors: [Color(hex: "1A1A1A")], startPoint: .leading, endPoint: .trailing)
    static let gradientSidebarActive = LinearGradient(
        colors: [Color(hex: "E8E8ED")], startPoint: .leading, endPoint: .trailing)
    static let gradientWarm = LinearGradient(
        colors: [Color.clear], startPoint: .leading, endPoint: .trailing)
}

// MARK: - Shadow Modifiers

extension View {
    func cardShadow() -> some View {
        self
            .shadow(color: .black.opacity(0.04), radius: 8, x: 0, y: 2)
            .shadow(color: .black.opacity(0.02), radius: 1, x: 0, y: 1)
    }

    func softShadow() -> some View {
        self.shadow(color: .black.opacity(0.03), radius: 4, x: 0, y: 1)
    }

    func elevatedShadow() -> some View {
        self
            .shadow(color: .black.opacity(0.06), radius: 12, x: 0, y: 4)
            .shadow(color: .black.opacity(0.02), radius: 2, x: 0, y: 1)
    }
}

// MARK: - E&W surfaces
//
// The look from the E&W UI design system: a soft grey "box" (group) holding rows that sit
// on it as white chips with a hairline shadow. Dark mode swaps the shadow for a 1px line
// and the chips for one lighter step.

extension View {
    /// Figma Shadow/XS: a hairline ring plus a tiny drop. Light mode only.
    func xsShadow(_ scheme: ColorScheme) -> some View {
        self
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.10), radius: 0.5, x: 0, y: 0)
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.07), radius: 1, x: 0, y: 0.66)
    }
}

struct ThemedCardModifier: ViewModifier {
    var padding: CGFloat = Constants.UI.cardPadding
    var cornerRadius: CGFloat = Constants.UI.radiusCard
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .boxPanel(cornerRadius: max(cornerRadius - Constants.UI.boxInset, 6))
            .padding(Constants.UI.boxInset)
            .boxFrame(cornerRadius: cornerRadius)
    }
}

extension View {
    /// Inner white panel of a box (Figma: white chip with Shadow/XS on gray-100).
    func boxPanel(cornerRadius: CGFloat = Constants.UI.radiusControl) -> some View {
        modifier(BoxPanelModifier(cornerRadius: cornerRadius))
    }

    /// Outer soft grey frame of a box.
    func boxFrame(cornerRadius: CGFloat = Constants.UI.radiusCard) -> some View {
        modifier(BoxFrameModifier(cornerRadius: cornerRadius))
    }
}

struct BoxPanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(Color.rowFill))
            .clipShape(shape)
            .overlay(shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.05) : Color.clear, lineWidth: 1))
            .xsShadow(colorScheme)
    }
}

struct BoxFrameModifier: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(Color.groupFill))
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03),
                    lineWidth: 1
                )
            )
    }
}

extension View {
    /// The box: a soft grey frame holding one white panel with the content.
    func themedCard(
        padding: CGFloat = Constants.UI.cardPadding,
        cornerRadius: CGFloat = Constants.UI.radiusCard
    ) -> some View {
        modifier(ThemedCardModifier(padding: padding, cornerRadius: cornerRadius))
    }
}

/// One row inside a box: white chip (light) or a lighter step (dark), radius 10.
struct RowChipModifier: ViewModifier {
    var isSelected = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
        content
            .background(shape.fill(Color.rowFill))
            .overlay(
                shape.strokeBorder(
                    isSelected
                        ? Color.textPrimary.opacity(colorScheme == .dark ? 0.55 : 0.85)
                        : (colorScheme == .dark ? Color.white.opacity(0.05) : Color.clear),
                    lineWidth: isSelected ? 1.25 : 1
                )
            )
            .xsShadow(colorScheme)
    }
}

extension View {
    func rowChip(selected: Bool = false) -> some View { modifier(RowChipModifier(isSelected: selected)) }
}

// MARK: - Reusable Button Styles

/// Primary: ink pill (black on light, white on dark).
struct STButtonPrimary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.labelMedium)
            .foregroundStyle(Color.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Color.accentPrimary, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .modifier(ClickActionPointerCursorModifier())
    }
}

/// Secondary: soft grey pill, no border.
struct STButtonSecondary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.labelMedium)
            .foregroundStyle(Color.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .controlChrome()
            .opacity(configuration.isPressed ? 0.7 : 1)
            .modifier(ClickActionPointerCursorModifier())
    }
}

/// The one main action on a screen: ink pill.
struct STButtonAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.labelMedium)
            .foregroundStyle(Color.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.accentBlue, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .modifier(ClickActionPointerCursorModifier())
    }
}

struct STButtonGhost: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.bodySmall)
            .foregroundStyle(Color.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                configuration.isPressed ? Color.bgHover : Color.clear,
                in: Capsule(style: .continuous)
            )
            .modifier(ClickActionPointerCursorModifier())
    }
}

/// Shared chrome for secondary buttons and menu fields: a soft filled pill.
struct ControlChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045))
            )
    }
}

extension View {
    func controlChrome() -> some View { modifier(ControlChrome()) }
}

/// Plain label with pointing-hand cursor (replaces `.plain` for clickable controls).
struct STPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(ClickActionPointerCursorModifier())
    }
}

extension ButtonStyle where Self == STPlainButtonStyle {
    static var stPlain: STPlainButtonStyle { STPlainButtonStyle() }
}

extension ButtonStyle where Self == STButtonPrimary {
    static var stPrimary: STButtonPrimary { STButtonPrimary() }
}

extension ButtonStyle where Self == STButtonSecondary {
    static var stSecondary: STButtonSecondary { STButtonSecondary() }
}

extension ButtonStyle where Self == STButtonAction {
    static var stAction: STButtonAction { STButtonAction() }
}

extension ButtonStyle where Self == STButtonGhost {
    static var stGhost: STButtonGhost { STButtonGhost() }
}

// MARK: - Text Field Style

/// Filled field, no border (E&W "Add people by email").
struct AppTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(Typography.bodySmall)
            .foregroundStyle(Color.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Color.bgHover,
                in: RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
            )
    }
}

extension TextFieldStyle where Self == AppTextFieldStyle {
    static var app: AppTextFieldStyle { AppTextFieldStyle() }
}

// MARK: - Selection State Helper

struct SelectionBackground: View {
    let isSelected: Bool
    let isHovered: Bool
    var cornerRadius: CGFloat = Constants.UI.sidebarItemCornerRadius

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                isSelected
                    ? Color.bgSelected
                    : (isHovered ? Color.bgHover : Color.clear)
            )
    }
}
