import AppKit
import SwiftUI

// MARK: - Control blue
//
// Buttons stay ink (E&W style). Selection controls (switches, checkboxes, radios, the
// selected tab text) use one blue, so "on" reads at a glance (owner, 2026-12-07).

extension Color {
    /// Blue for switches, checkboxes and radios.
    static let controlAccent = Color(
        nsColor: NSColor(
            name: "controlAccent",
            dynamicProvider: { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(hex: "2E8BFF")
                    : NSColor(hex: "0070EB")
            }))
}

// MARK: - Switch

/// A drawn switch: blue track when on, soft grey when off, white knob. Drawn by hand so it
/// looks the same everywhere (and in offscreen snapshots, where native switches are blank).
struct AppSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        AppSwitch(configuration: configuration)
    }
}

private struct AppSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    // Every switch in Hum sits at the end of a row that already names it, so the label is
    // only read by VoiceOver, never drawn (a custom style can't see `.labelsHidden()`).
    var body: some View {
        track
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }

    private var track: some View {
        let on = configuration.isOn
        let offFill = colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.18)
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { configuration.isOn.toggle() }
        } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(on ? Color.controlAccent : offFill)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                    .padding(2)
            }
            .frame(width: 32, height: 18)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: on)
    }
}

// MARK: - Checkbox

/// Rounded-square checkbox: blue with a white tick when on, a light outline when off.
struct AppCheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        AppCheckbox(configuration: configuration)
    }
}

private struct AppCheckbox: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.12)) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: 8) {
                let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                ZStack {
                    shape.fill(configuration.isOn ? Color.controlAccent : Color.clear)
                    shape.strokeBorder(
                        configuration.isOn ? Color.clear : Color.textMuted.opacity(0.6), lineWidth: 1.25)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                .frame(width: 16, height: 16)
                configuration.label
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

extension ToggleStyle where Self == AppSwitchToggleStyle {
    static var appSwitch: AppSwitchToggleStyle { AppSwitchToggleStyle() }
}

extension ToggleStyle where Self == AppCheckboxToggleStyle {
    static var appCheckbox: AppCheckboxToggleStyle { AppCheckboxToggleStyle() }
}

// MARK: - Radio

/// Radio dot: filled blue with a white centre when chosen, a light ring when not.
struct AppRadioDot: View {
    let isSelected: Bool
    var isEnabled: Bool = true

    var body: some View {
        ZStack {
            Circle()
                .fill(isSelected ? Color.controlAccent : Color.clear)
            Circle()
                .strokeBorder(Color.textMuted.opacity(isEnabled ? 0.55 : 0.3), lineWidth: 1.25)
                .opacity(isSelected ? 0 : 1)
            if isSelected {
                Circle().fill(Color.white).frame(width: 6, height: 6)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .frame(width: 16, height: 16)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isSelected)
    }
}

// MARK: - Segmented tabs

/// Shared size for pill tabs (Hold / Toggle, Week / Month, On this Mac / Cloud).
enum SegmentMetrics {
    static let height: CGFloat = 30
    static let horizontalPadding: CGFloat = 16
    static let trackPadding: CGFloat = 3
    static let font: Font = .inter(13.5, 475)
}
