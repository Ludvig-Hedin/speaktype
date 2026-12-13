import SwiftUI
import UIKit

/// Hum's colours (the Mac app's tokens): ink buttons, blue only for "on" states,
/// a warm grey frame with white panels.
enum Theme {
    static let ink = dynamic(light: 0x0A0A0A, dark: 0xFDFDFD)
    static let onInk = dynamic(light: 0xFDFDFD, dark: 0x0A0A0A)
    static let blue = dynamic(light: 0x0070EB, dark: 0x2E8BFF)
    static let green = dynamic(light: 0x1F9D55, dark: 0x3CCB7F)
    static let red = dynamic(light: 0xD92D20, dark: 0xFF6B5E)
    static let frame = dynamic(light: 0xF2F1EE, dark: 0x111111)
    static let panel = dynamic(light: 0xFFFFFF, dark: 0x1E1E1E)
    static let secondary = dynamic(light: 0x6B6B68, dark: 0x9B9B98)
    static let hairline = Color.primary.opacity(0.08)

    /// Apple's keyboard keys (measured from iOS 26): every key, shift and return included,
    /// is white in light mode and dark grey in dark mode, with no shadow.
    static let key = dynamic(light: 0xFFFFFF, dark: 0x434343)
    static let keyPressed = dynamic(light: 0xB4B7BD, dark: 0x6B6B6B)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Live level bars, shared by the app and the keyboard.
struct LevelBars: View {
    var level: Float
    var color: Color = Theme.ink
    var count = 5

    private let shape: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.5, 0.85, 0.6]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: 4 + 14 * CGFloat(min(1, max(0, level))) * shape[index % shape.count])
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

extension Duration {
    /// 0:07, 1:24
    var clock: String {
        let seconds = Int(components.seconds)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}
