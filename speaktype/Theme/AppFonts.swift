import AppKit
import CoreText
import SwiftUI

/// Hum's two typefaces, bundled so every Mac shows the same thing:
/// Inter for everything people read, Geist Mono (small capitals) for labels and meta.
/// Both are SIL Open Font License fonts shipped in Resources/Fonts.
enum AppFonts {
    static let interFamily = "Inter Variable"
    static let monoFamily = "Geist Mono"

    private static var registered = false

    /// Call once before the first view draws.
    static func register() {
        guard !registered else { return }
        registered = true
        let urls = (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
        for url in urls where ["InterVariable", "GeistMono-Variable"].contains(url.deletingPathExtension().lastPathComponent) {
            // Already installed on this Mac is fine: the system copy is used.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Exact variable weight (Figma uses 450 / 475 / 550), falling back to SF Pro.
    static func nsFont(family: String, size: CGFloat, weight: CGFloat) -> NSFont {
        let wght = 0x7767_6874  // 'wght'
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: family,
            NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ])
        if let font = NSFont(descriptor: descriptor, size: size), font.familyName == family {
            return font
        }
        return NSFont.systemFont(ofSize: size, weight: systemWeight(weight))
    }

    private static func systemWeight(_ weight: CGFloat) -> NSFont.Weight {
        switch weight {
        case ..<350: return .light
        case ..<460: return .regular
        case ..<520: return .medium
        case ..<620: return .semibold
        default: return .bold
        }
    }

    /// SwiftUI weight → Inter axis value, tuned to the design system's lighter feel.
    static func axis(for weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight, .thin: return 250
        case .light: return 350
        case .medium: return 475
        case .semibold: return 550
        case .bold: return 620
        case .heavy, .black: return 700
        default: return 450
        }
    }
}

extension Font {
    /// Inter at an exact variable weight.
    static func inter(_ size: CGFloat, _ weight: CGFloat = 450) -> Font {
        Font(AppFonts.nsFont(family: AppFonts.interFamily, size: size, weight: weight))
    }

    /// Drop-in for `.system(size:weight:design:)`: Inter, or Geist Mono for `.monospaced`.
    static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        if design == .monospaced {
            return .geistMono(size, AppFonts.axis(for: weight) - 50)
        }
        return .inter(size, AppFonts.axis(for: weight))
    }

    /// Geist Mono, used in small capitals for labels and meta.
    static func geistMono(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
        Font(AppFonts.nsFont(family: AppFonts.monoFamily, size: size, weight: weight))
    }
}

/// Small monospaced capitals ("PEOPLE WITH ACCESS", "SURVEY CREATED").
struct MonoLabel: View {
    let text: String
    var color: Color = .textMuted
    var size: CGFloat = 10.5

    init(_ text: String, color: Color = .textMuted, size: CGFloat = 10.5) {
        self.text = text
        self.color = color
        self.size = size
    }

    var body: some View {
        Text(text.uppercased())
            .font(.geistMono(size))
            .tracking(0.2)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}
