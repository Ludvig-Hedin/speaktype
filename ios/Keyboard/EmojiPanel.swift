import SwiftUI
import UniformTypeIdentifiers

enum Reactions {
    static let moods = ["thumbs-up", "big-eyes", "laugh", "bored", "love", "facepalm", "cool", "wink", "shocked", "party"]
    static let key = "reaction-avatar-v1"

    static func face() -> Data? {
        #if DEBUG
        if SnapshotMode.active { return SelfieReactions.sample }
        #endif
        return Bridge.readData(key)
    }

    static func data(_ mood: String, face: Data?, animated: Bool) throws -> Data {
        if let face { return try SelfieReactions.render(face, mood: mood, animated: animated) }
        guard let url = Bundle.main.url(forResource: "retro-" + mood, withExtension: animated ? "gif" : "png")
        else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: url)
    }
}

struct EmojiMatches: View {
    @ObservedObject var typing: Typing
    @State private var response: (query: String, hits: [String])?

    var body: some View {
        let query = typing.search ?? ""
        let recent = typing.recent
        let hits = query.isEmpty ? EmojiCatalog.results(category: .recent, recent: recent)
            : (response?.query == query ? response?.hits : nil)
        Group {
            if let hits, hits.isEmpty {
                Text("No emoji found").font(.system(size: 14)).foregroundStyle(Theme.secondary)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(hits ?? [], id: \.self) { emoji in
                            Button { typing.chooseEmoji(emoji) } label: {
                                Text(emoji).font(.system(size: 26))
                                    .frame(width: 44, height: 36).contentShape(Rectangle())
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .id(query)
            }
        }
        .task(id: query) {
            // The first query also creates the bilingual index. Keep it off the touch thread.
            guard !query.isEmpty else { return }
            let results = await Task.detached(priority: .userInitiated) {
                EmojiCatalog.results(query: query, recent: recent)
            }.value
            guard !Task.isCancelled, typing.search == query else { return }
            response = (query, results)
        }
    }
}

/// The leading column determines the highlighted category. Keeping one horizontal
/// strip lets a swipe continue from the last emoji of one group into the next.
private enum EmojiSection: Hashable {
    case emoji(EmojiCatalog.Category), me, retro

    static let all = EmojiCatalog.Category.allCases.map(EmojiSection.emoji) + [.me, .retro]

    var panel: Typing.Panel {
        switch self {
        case .emoji: return .emoji
        case .me: return .me
        case .retro: return .retro
        }
    }

    var icon: (symbol: String, name: String) {
        switch self {
        case .emoji(.recent): return ("clock", "Recent")
        case .emoji(.faces): return ("face.smiling", "Smileys and people")
        case .emoji(.animals): return ("dog", "Animals and nature")
        case .emoji(.food): return ("carrot", "Food and drink")
        case .emoji(.activities): return ("soccerball", "Activities")
        case .emoji(.travel): return ("car", "Travel and places")
        case .emoji(.objects): return ("lightbulb", "Objects")
        case .emoji(.symbols): return ("heart", "Symbols")
        case .emoji(.flags): return ("flag", "Flags")
        case .me: return ("person.crop.circle", "Me")
        case .retro: return ("arcade.stick", "Retro")
        }
    }
}

private struct EmojiColumn: Hashable {
    let section: EmojiSection
    var offset = 0

    static let first = EmojiColumn(section: .emoji(.recent))
    static let all: [EmojiColumn] = EmojiSection.all.flatMap { section -> [EmojiColumn] in
        guard case let .emoji(category) = section else { return [EmojiColumn(section: section)] }
        let count = EmojiCatalog.results(category: category, recent: []).count
        return stride(from: 0, to: count, by: 4).map { EmojiColumn(section: section, offset: $0) }
    }
}

struct EmojiPanel: View {
    /// Builds the emoji pages and loads the emoji font, away from the main thread.
    nonisolated static func warmUp() {
        guard !EmojiColumn.all.isEmpty else { return }
        let first = EmojiCatalog.results(category: .recent, recent: []).joined()
        let size = CGSize(width: 1000, height: 44)
        _ = UIGraphicsImageRenderer(size: size).image { _ in
            (first as NSString).draw(in: CGRect(origin: .zero, size: size), withAttributes: [.font: UIFont.systemFont(ofSize: 35)])
        }
    }

    @ObservedObject var model: KeyboardModel
    @ObservedObject var typing: Typing
    @State private var animated = false
    @State private var face: Data?
    @State private var feedback: String?
    @State private var copying: Task<Void, Never>?
    @State private var column: EmojiColumn? = .first
    @State private var section: EmojiSection = .emoji(.recent)

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 48).padding(.horizontal, 9)
            browser
            HStack(spacing: 0) {
                Button(action: typing.toggleEmoji) {
                    Text("ABC").font(.system(size: 15))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Letters")
                if model.showsGlobe {
                    Button(action: model.nextKeyboard) {
                        Image(systemName: "globe").font(.system(size: 18))
                            .frame(width: 32, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Next keyboard")
                }
                categories
                DeleteKey(action: { typing.delete() }).frame(width: 40)
            }
            .frame(height: 46).padding(.horizontal, 3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .onChange(of: typing.panel, initial: true) { _, panel in
            cancelCopy()
            guard let panel else { return }
            if section.panel != panel {
                switch panel {
                case .emoji: column = .first
                case .me: column = EmojiColumn(section: .me)
                case .retro: column = EmojiColumn(section: .retro)
                }
                section = column?.section ?? .emoji(.recent)
            }
        }
        .onChange(of: animated) { cancelCopy() }
        .onDisappear { cancelCopy() }
    }

    @ViewBuilder private var header: some View {
        if typing.panel == .emoji {
            Button(action: typing.searchEmoji) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 18))
                    Text("Search Emoji").font(.system(size: 17))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.ink.opacity(0.52))
                .padding(.horizontal, 13).frame(height: 40)
                .background(Theme.ink.opacity(0.11), in: Capsule())
                .frame(height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("Search emoji")
        } else {
            HStack(spacing: 6) {
                Text(feedback ?? instruction)
                    .font(.system(size: 14)).multilineTextAlignment(.leading)
                    .lineLimit(2).minimumScaleFactor(0.82)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 5)
                Picker("Format", selection: $animated) {
                    Text("Still").tag(false)
                    Text("GIF").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 112)
            }
        }
    }

    private var browser: some View {
        GeometryReader { geo in
            let cell = geo.size.width / 7
            let row = geo.size.height / 4
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(EmojiColumn.all, id: \.self) { item in
                        Group {
                            switch item.section {
                            case let .emoji(category):
                                emojiColumn(category, offset: item.offset, width: cell, height: row)
                            case .me:
                                personal.frame(width: geo.size.width)
                                    .onAppear { if model.hasFullAccess { face = Reactions.face() } }
                            case .retro:
                                reactionGrid(face: nil).frame(width: geo.size.width)
                            }
                        }
                        .frame(height: geo.size.height)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $column, anchor: .leading)
            .onChange(of: column?.section) { _, current in
                guard let current, typing.panel != nil else { return }
                section = current
                if typing.panel != current.panel { typing.panel = current.panel }
            }
        }
        .padding(.horizontal, 11)
    }

    private func emojiColumn(_ category: EmojiCatalog.Category, offset: Int, width: CGFloat, height: CGFloat) -> some View {
        let symbols = EmojiCatalog.results(category: category, recent: typing.recent)
        return VStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { row in
                if symbols.indices.contains(offset + row) {
                    let emoji = symbols[offset + row]
                    Button { typing.chooseEmoji(emoji) } label: {
                        Text(emoji).font(.system(size: min(35, min(width, height) * 0.72)))
                            .frame(width: width, height: height).contentShape(Rectangle())
                    }
                } else {
                    Color.clear.frame(width: width, height: height)
                }
            }
        }
    }

    private var categories: some View {
        GeometryReader { geo in
            let width = max(24, geo.size.width / CGFloat(EmojiSection.all.count))
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(EmojiSection.all, id: \.self) { item in
                            let selected = item == section
                            Button { column = EmojiColumn(section: item) } label: {
                                Image(systemName: item.icon.symbol)
                                    .font(.system(size: 16, weight: .regular))
                                    .frame(width: width, height: 44)
                                    .background {
                                        if selected {
                                            Circle().fill(Theme.ink.opacity(0.14))
                                                .frame(width: min(width, 31))
                                        }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(item.icon.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(item)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: section) { _, current in
                    reader.scrollTo(current)
                }
            }
        }
        .frame(height: 44)
    }

    @ViewBuilder private var personal: some View {
        if !model.hasFullAccess {
            Text("Allow Full Access to use your reactions.").font(.system(size: 15))
        } else if let face {
            reactionGrid(face: face)
        } else {
            Button("Choose a selfie in Hum") {
                model.showReactions { success in
                    if !success { feedback = "Hum › Settings › Hum keyboard" }
                }
            }
            .font(.system(size: 16, weight: .medium)).padding()
            .background(Theme.key, in: Capsule())
        }
    }

    private var instruction: String {
        if typing.panel == .emoji || (typing.panel == .me && face == nil) { return "" }
        return model.hasFullAccess ? "Tap to copy, then paste" : "Allow Full Access to copy"
    }

    private func reactionGrid(face: Data?) -> some View {
        GeometryReader { geo in
            let side = min((geo.size.width - 12) / 5, (geo.size.height - 4) / 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 4) {
                ForEach(Reactions.moods, id: \.self) { mood in
                    Button {
                        // The end of the flags can share the screen with a partial Me page.
                        // A tap there finishes navigating before any clipboard action.
                        let target: EmojiSection = face == nil ? .retro : .me
                        if section == target { copy(mood, face: face) }
                        else { column = EmojiColumn(section: target) }
                    } label: {
                        ReactionThumbnail(mood: mood, face: face)
                            .frame(width: side, height: side).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Copy " + mood.replacingOccurrences(of: "-", with: " ") + (animated ? " GIF" : " image"))
                }
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
        }
    }

    private func cancelCopy() {
        copying?.cancel()
        feedback = nil
    }

    private func copy(_ mood: String, face: Data?) {
        guard model.hasFullAccess, !SnapshotMode.active else { return }
        cancelCopy()
        let gif = animated
        copying = Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Reactions.data(mood, face: face, animated: gif)
                }.value
                guard !Task.isCancelled, model.hasFullAccess, typing.panel == (face == nil ? .retro : .me) else { return }
                let type = gif ? UTType.gif : UTType.png
                UIPasteboard.general.setItems([[type.identifier: data]], options: [.localOnly: true])
                feedback = gif ? "GIF copied. Paste in the chat." : "Image copied. Paste in the chat."
                UIAccessibility.post(notification: .announcement, argument: feedback)
            } catch {
                if !Task.isCancelled { feedback = "Couldn’t copy. Try again." }
            }
        }
    }
}

struct ReactionThumbnail: View {
    let mood: String
    let face: Data?
    @State private var preview: UIImage?

    var body: some View {
        Group {
            if let preview { Image(uiImage: preview).resizable().interpolation(.none).scaledToFit() }
            else { Color.clear }
        }.task(id: face) {
            let bytes = await Task.detached(priority: .userInitiated) { [mood, face] in
                try? Reactions.data(mood, face: face, animated: false)
            }.value
            if !Task.isCancelled { preview = bytes.flatMap { UIImage(data: $0) } }
        }
    }
}
