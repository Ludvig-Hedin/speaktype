import SwiftUI

/// One-time news for everyone who already uses the app: SpeakType is called Hum now.
struct RenameNotice: View {
    let close: () -> Void

    private static let iconSize: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            icons
            VStack(alignment: .leading, spacing: 6) {
                Text("SpeakType is now called Hum")
                    .font(Typography.displaySmall)
                    .appleTitleTracking()
                    .foregroundStyle(Color.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("It’s the same app with a new name and icon. Your dictations, shortcuts and settings are still here.")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textSecondary)
                    .lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Got it", action: close)
                    .buttonStyle(.stPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        // Clears the close button, which sits on the content.
        .padding(.top, 44)
        .padding(.bottom, 24)
        .frame(width: 400)
        .background(Color.bgContent)
    }

    private var icons: some View {
        HStack(spacing: 8) {
            // Drawn like macOS draws app icons: rounded, with a clear margin around it.
            Image("SpeakTypeIcon")
                .resizable()
                .frame(width: Self.iconSize * 0.805, height: Self.iconSize * 0.805)
                .clipShape(RoundedRectangle(cornerRadius: Self.iconSize * 0.18, style: .continuous))
                .frame(width: Self.iconSize, height: Self.iconSize)
            Image(systemName: "arrow.right")
                .font(.app(size: 14, weight: .medium))
                .foregroundStyle(Color.textMuted)
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
        // Line the first icon's visible edge up with the text.
        .padding(.leading, -6)
        .accessibilityHidden(true)
    }
}

extension RenameNotice {
    private static let seenKey = "renameNoticeSeen"

    /// Everyone who set the app up before this news existed gets it, until they close it.
    /// Someone still in setup starts with the name Hum and never needs it.
    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: seenKey) { return false }
        guard defaults.bool(forKey: "hasCompletedOnboarding") else {
            markSeen(defaults: defaults)
            return false
        }
        return true
    }

    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey)
    }
}
