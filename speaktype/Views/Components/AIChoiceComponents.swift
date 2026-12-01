import AppKit
import SwiftUI

// MARK: - Logo

/// A company or model logo at a fixed size. Monochrome logos follow the text color; colored
/// ones (Claude, Gemini, Mistral…) keep their own colors.
struct ProviderLogo: View {
    let asset: String
    var size: CGFloat = 18

    var body: some View {
        Image(asset)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .foregroundStyle(Color.textPrimary)
            .accessibilityHidden(true)
    }
}

// MARK: - Rating

/// "Quality ▮▮▮▮▯" — five short bars, one per point. Monochrome so it never competes with
/// the one blue action on the page.
struct RatingMeter: View {
    let label: String
    let value: Int
    var maxValue: Int = 5

    var body: some View {
        HStack(spacing: 5) {
            Text(label)
                .font(Typography.captionSmall)
                .foregroundStyle(Color.textMuted)
            HStack(spacing: 2) {
                ForEach(0..<maxValue, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(index < value ? Color.textSecondary : Color.textMuted.opacity(0.28))
                        .frame(width: 3, height: 9)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value) of \(maxValue)")
    }
}

/// One line of facts under a model name: quality, speed and what it costs or uses.
struct ModelFactsLine: View {
    let rating: ModelRating
    let cost: String?

    var body: some View {
        HStack(spacing: 12) {
            RatingMeter(label: "Quality", value: rating.quality)
            RatingMeter(label: "Speed", value: rating.speed)
            if let cost {
                Text(cost)
                    .font(Typography.captionSmall.monospacedDigit())
                    .foregroundStyle(Color.textMuted)
            }
        }
    }
}

enum CostFormat {
    /// "$0.27 an hour" for speech to text.
    static func perHour(_ pricePerMinute: Double?) -> String? {
        guard let pricePerMinute else { return nil }
        return String(format: "$%.2f an hour", pricePerMinute * 60)
    }

    /// "$0.12 per 1,000 dictations" for writing polish.
    static func perThousand(_ price: Double?) -> String? {
        guard let price else { return nil }
        return String(format: "$%.2f per 1,000 dictations", price)
    }
}

// MARK: - Radio

struct ChoiceRadio: View {
    let isSelected: Bool
    var isEnabled: Bool = true

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(
                    isSelected ? Color.accentBlue : Color.textMuted.opacity(isEnabled ? 0.55 : 0.3),
                    lineWidth: isSelected ? 1.5 : 1.25
                )
                .frame(width: 16, height: 16)
            if isSelected {
                Circle().fill(Color.accentBlue).frame(width: 8, height: 8)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isSelected)
    }
}

// MARK: - Company header inside a model list

/// Small header above one company's models: logo, name and whether its key is in place.
struct ProviderGroupHeader: View {
    let provider: AIProvider
    let hasKey: Bool
    var modelCount: Int = 0
    var isExpanded: Bool = true
    var onToggle: () -> Void = {}
    let onAddKey: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            if hasKey {
                label
            } else {
                Button(action: onToggle) {
                    HStack(spacing: 8) {
                        label
                        Text(modelCount == 1 ? "1 model" : "\(modelCount) models")
                            .font(Typography.caption)
                            .foregroundStyle(Color.textMuted)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.textMuted)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.stPlain)
                .accessibilityLabel("\(isExpanded ? "Hide" : "Show") \(provider.displayName) models")
            }
            Spacer(minLength: 0)
            if !hasKey {
                Button("Add key", action: onAddKey)
                    .buttonStyle(.stPlain)
                    .font(Typography.labelSmall)
                    .foregroundStyle(Color.accentBlue)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, hasKey || isExpanded ? 14 : 12)
        .padding(.bottom, hasKey || isExpanded ? 6 : 12)
    }

    private var label: some View {
        HStack(spacing: 8) {
            ProviderLogo(asset: provider.logoAsset, size: 14)
            Text(provider.displayName)
                .font(Typography.labelSmall)
                .foregroundStyle(Color.textSecondary)
        }
    }
}

// MARK: - Model row

/// One pickable model: radio, logo, name, a short note, and the quality / speed / cost line.
/// Without the company's key the row stays readable but dimmed; tapping it asks for the key.
struct ModelChoiceRow: View {
    let logo: String
    let name: String
    let note: String
    let rating: ModelRating
    let cost: String?
    let isSelected: Bool
    var isAvailable: Bool = true
    var badge: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                ChoiceRadio(isSelected: isSelected, isEnabled: isAvailable)
                    .opacity(isSelected && !isAvailable ? 0.5 : 1)
                ProviderLogo(asset: logo, size: 20)
                    .opacity(isAvailable ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(Typography.titleMedium)
                            .foregroundStyle(isAvailable ? Color.textPrimary : Color.textSecondary)
                        if let badge {
                            Text(badge)
                                .font(Typography.badge)
                                .foregroundStyle(Color.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.bgHover))
                        }
                    }
                    HStack(spacing: 4) {
                        if isSelected && !isAvailable {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.accentWarning)
                        }
                        Text(note)
                            .font(Typography.caption)
                            .foregroundStyle(isSelected && !isAvailable ? Color.textSecondary : Color.textMuted)
                            .lineLimit(1)
                    }
                    ModelFactsLine(rating: rating, cost: cost)
                        .padding(.top, 2)
                        .opacity(isAvailable ? 1 : 0.6)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                Rectangle().fill(isHovered ? Color.bgHover.opacity(0.55) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.stPlain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Key field

/// The one way to type an API key: a calm field with a paste button inside, Save, and a
/// live check against the company so the user knows right away whether it works.
struct APIKeyEntry: View {
    let provider: AIProvider
    var onSaved: () -> Void = {}
    var onCancel: (() -> Void)? = nil
    /// Dev screenshots only: start in a given state.
    var previewState: EntryState? = nil
    var previewKey: String = ""

    @State private var key = ""
    @State private var state: EntryState = .idle
    @FocusState private var focused: Bool

    init(
        provider: AIProvider, onSaved: @escaping () -> Void = {}, onCancel: (() -> Void)? = nil,
        previewState: EntryState? = nil, previewKey: String = ""
    ) {
        self.provider = provider
        self.onSaved = onSaved
        self.onCancel = onCancel
        self.previewState = previewState
        self.previewKey = previewKey
        if let previewState {
            _state = State(initialValue: previewState)
            _key = State(initialValue: previewKey)
        }
    }

    enum EntryState: Equatable {
        case idle
        case checking
        case rejected
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "key")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.textMuted)
                    SecureField(provider.keyPlaceholder, text: $key)
                        .textFieldStyle(.plain)
                        .font(Typography.bodySmall)
                        .focused($focused)
                        .onSubmit(save)
                        .disabled(state == .checking)
                    if key.isEmpty {
                        Button("Paste") { pasteFromClipboard() }
                            .buttonStyle(.stPlain)
                            .font(Typography.labelSmall)
                            .foregroundStyle(Color.textSecondary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
                        .fill(Color.bgCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
                        .strokeBorder(
                            state == .rejected ? Color.accentError.opacity(0.7)
                                : (focused ? Color.accentBlue.opacity(0.7) : Color.border),
                            lineWidth: focused || state == .rejected ? 1 : 0.5
                        )
                )
                .animation(.easeOut(duration: 0.15), value: focused)

                Button(action: save) {
                    HStack(spacing: 6) {
                        if state == .checking {
                            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 12, height: 12)
                        }
                        Text(state == .checking ? "Checking" : "Save")
                    }
                    .frame(minWidth: 52)
                }
                .buttonStyle(.stAction)
                .disabled(trimmed.isEmpty || state == .checking)

                if let onCancel {
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.stPlain)
                        .font(Typography.labelMedium)
                        .foregroundStyle(Color.textSecondary)
                }
            }

            HStack(spacing: 4) {
                if state == .rejected {
                    Text("\(provider.shortName) didn't accept this key. Check that you copied all of it.")
                        .foregroundStyle(Color.accentError)
                } else {
                    Text("Don't have one?")
                        .foregroundStyle(Color.textMuted)
                    Button("Get a key from \(provider.shortName) ↗") { NSWorkspace.shared.open(provider.apiKeyURL) }
                        .buttonStyle(.stPlain)
                        .foregroundStyle(Color.accentBlue)
                }
            }
            .font(Typography.caption)
        }
        .onAppear {
            if previewState == nil { focused = true }
        }
        .onChange(of: key) { _, _ in if state == .rejected && previewState == nil { state = .idle } }
    }

    private func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string) {
            key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func save() {
        let candidate = trimmed
        guard !candidate.isEmpty, state != .checking else { return }
        state = .checking
        Task {
            let outcome = await AIProviderKeyCheck.check(provider, key: candidate)
            if outcome == .rejected {
                state = .rejected
                return
            }
            // A key we couldn't check (offline) is saved anyway; the first dictation will tell.
            if RemoteAPIKeyStore.save(candidate, account: provider.keychainAccount) {
                key = ""
                state = .idle
                onSaved()
            } else {
                state = .rejected
            }
        }
    }
}

// MARK: - Connected services row

/// One company in the API keys list. Connected: masked key and a menu. Not connected: an
/// "Add key" button that opens the key field right in the row.
struct APIKeyRow: View {
    let provider: AIProvider
    @Binding var expanded: AIProvider?

    @State private var hasKey = false
    @State private var maskedKey: String?
    @State private var fromEnvironment = false
    @State private var justSaved = false

    private var isEditing: Bool { expanded == provider }

    init(provider: AIProvider, expanded: Binding<AIProvider?>) {
        self.provider = provider
        self._expanded = expanded
        #if DEBUG
        if DebugSnapshotRenderer.isActive {
            let key = RemoteAPIKeyStore.read(account: provider.keychainAccount, envVar: provider.envVar)
            _hasKey = State(initialValue: key != nil)
            _maskedKey = State(initialValue: key.map(Self.mask))
        }
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ProviderLogo(asset: provider.logoAsset, size: 22)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                        .font(Typography.titleMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text(hasKey ? [provider.usageLabel, maskedKey].compactMap { $0 }.joined(separator: " · ")
                         : "\(provider.tagline) · \(provider.usageLabel)")
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if isEditing {
                APIKeyEntry(
                    provider: provider,
                    onSaved: {
                        withAnimation(.easeOut(duration: 0.2)) { expanded = nil }
                        justSaved = true
                        refresh()
                    },
                    onCancel: { withAnimation(.easeOut(duration: 0.18)) { expanded = nil } }
                )
                .padding(.leading, 56)
                .padding(.trailing, 16)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: RemoteAPIKeyStore.didChangeNotification)) { _ in
            refresh()
        }
    }

    @ViewBuilder private var trailing: some View {
        if hasKey && !isEditing {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle().fill(Color.accentSuccess).frame(width: 6, height: 6)
                    Text(justSaved ? "Key works" : "Connected")
                        .font(Typography.labelSmall)
                        .foregroundStyle(Color.textSecondary)
                }
                if !fromEnvironment {
                    Menu {
                        Button("Replace key") { withAnimation(.easeOut(duration: 0.2)) { expanded = provider } }
                        Button("Open \(provider.shortName) keys page") { NSWorkspace.shared.open(provider.apiKeyURL) }
                        Divider()
                        Button("Remove key", role: .destructive) {
                            RemoteAPIKeyStore.delete(account: provider.keychainAccount)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.textSecondary)
                            .frame(width: 26, height: 24)
                            .contentShape(Rectangle())
                    }
                    .appMenuStyle()
                    .fixedSize()
                    .clickActionPointerCursor()
                    .accessibilityLabel("\(provider.displayName) key options")
                }
            }
        } else if !isEditing {
            Button("Add key") { withAnimation(.easeOut(duration: 0.2)) { expanded = provider } }
                .buttonStyle(.stSecondary)
        }
    }

    private func refresh() {
        let account = provider.keychainAccount
        let envVar = provider.envVar
        #if DEBUG
        if DebugSnapshotRenderer.isActive {
            let key = RemoteAPIKeyStore.read(account: account, envVar: envVar)
            hasKey = key != nil
            maskedKey = key.map(Self.mask)
            return
        }
        #endif
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (String?, Bool) in
                let env = ProcessInfo.processInfo.environment[envVar]?.isEmpty == false
                return (RemoteAPIKeyStore.read(account: account, envVar: envVar), env)
            }.value
            hasKey = result.0 != nil
            maskedKey = result.0.map(Self.mask)
            fromEnvironment = result.1
        }
    }

    /// "sk-or-v1…3fA9": enough to recognise the key, never enough to use it.
    static func mask(_ key: String) -> String {
        guard key.count > 12 else { return String(repeating: "•", count: 8) }
        return "\(key.prefix(8))…\(key.suffix(4))"
    }
}

// MARK: - Segmented control

/// Compact segmented control matching the Hold / Toggle picker in Settings.
struct AppSegmentedControl<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = selection == option.value
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(Typography.labelMedium)
                        .foregroundStyle(selected ? Color.textPrimary : Color.textMuted)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .frame(maxWidth: .infinity)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: Constants.UI.radiusSmall - 2, style: .continuous)
                                    .fill(Color.segmentSelected)
                                    .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.stPlain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Constants.UI.radiusSmall, style: .continuous)
                .fill(Color.bgHover)
        )
    }
}
