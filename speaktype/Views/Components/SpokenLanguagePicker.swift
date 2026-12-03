import SwiftUI

/// Pick every language you speak. Picked ones sit on top in the order you chose them;
/// none picked means auto-detect.
struct SpokenLanguagePicker: View {
    @Binding var selection: String
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// The top group is fixed when the picker opens, so rows never jump under the pointer.
    @State private var pinned: [String]?

    private var picked: [String] { DictationHints.languages(for: selection) }
    private var topGroup: [String] { pinned ?? picked }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var matches: [(code: String, name: String)] {
        let all = SpokenLanguageSection.languageOptions
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else { return all.filter { !topGroup.contains($0.code) } }
        return all.filter { language in
            // English name, the language's own name ("svenska"), or its code.
            let native = Locale(identifier: language.code).localizedString(forLanguageCode: language.code) ?? ""
            return [language.name, native].contains {
                $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
            } || language.code.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.textMuted)
                TextField("Search languages", text: $query)
                    .textFieldStyle(.plain)
                    .font(Typography.bodySmall)
                    .focused($searchFocused)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                Color.bgHover,
                in: RoundedRectangle(cornerRadius: Constants.UI.radiusSmall, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Constants.UI.radiusSmall, style: .continuous)
                    .strokeBorder(Color.border, lineWidth: 0.5)
            )
            .padding(10)

            RowDivider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if trimmedQuery.isEmpty {
                        row(name: "Auto-detect", isOn: picked.isEmpty) { selection = "auto" }
                        ForEach(topGroup, id: \.self) { code in
                            row(name: SpokenLanguageSection.name(for: code), isOn: picked.contains(code)) { toggle(code) }
                        }
                        RowDivider().padding(.vertical, 4)
                    }
                    ForEach(matches, id: \.code) { language in
                        row(name: language.name, isOn: picked.contains(language.code)) { toggle(language.code) }
                    }
                    if matches.isEmpty {
                        Text("No language called “\(trimmedQuery)”")
                            .font(Typography.caption)
                            .foregroundStyle(Color.textMuted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                }
                .padding(6)
            }
            .frame(height: 300)
        }
        .frame(width: 260)
        .onAppear {
            pinned = picked
            guard !DebugSnapshotActive.isActive else { return }
            // A popover takes focus a moment after it opens.
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func toggle(_ code: String) {
        var codes = picked
        if let index = codes.firstIndex(of: code) {
            codes.remove(at: index)
        } else {
            codes.append(code)
        }
        selection = DictationHints.selection(for: codes)
    }

    private func row(name: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        LanguageRow(name: name, isOn: isOn, action: action)
    }
}

private struct LanguageRow: View {
    let name: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentBlue)
                    .opacity(isOn ? 1 : 0)
                    .frame(width: 14)
                Text(name)
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                hovering ? Color.bgHover : Color.clear,
                in: RoundedRectangle(cornerRadius: Constants.UI.radiusSmall, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lets shared views skip focus and other live-only work while a DEBUG snapshot renders.
enum DebugSnapshotActive {
    static var isActive: Bool {
        #if DEBUG
            DebugSnapshotRenderer.isActive
        #else
            false
        #endif
    }
}
