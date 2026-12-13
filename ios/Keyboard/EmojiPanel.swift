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

    var body: some View {
        let hits = EmojiCatalog.results(query: typing.search ?? "", recent: typing.recent)
        if hits.isEmpty {
            Text("No emoji found").font(.system(size: 14)).foregroundStyle(Theme.secondary)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(hits, id: \.self) { emoji in
                        Button(emoji) { typing.chooseEmoji(emoji) }
                            .font(.system(size: 26)).frame(width: 44, height: 36)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .id(typing.search)
        }
    }
}

struct EmojiPanel: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typing: Typing
    @State private var animated = false
    @State private var face: Data?
    @State private var feedback: String?
    @State private var copying: Task<Void, Never>?
    private var selection: Binding<Typing.Panel> {
        Binding(get: { typing.panel ?? .emoji }, set: { if typing.panel != nil { typing.panel = $0 } })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Reactions", selection: selection) {
                    ForEach(Typing.Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if typing.panel == .emoji {
                    Button(action: typing.searchEmoji) {
                        Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
                    }.accessibilityLabel("Search emoji")
                } else {
                    Picker("Format", selection: $animated) {
                        Text("Still").tag(false)
                        Text("GIF").tag(true)
                    }
                    .pickerStyle(.segmented).frame(width: 112)
                }
            }.frame(height: 48).padding(.horizontal, 10)
            TabView(selection: selection) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 0)], spacing: 0) {
                        ForEach(EmojiCatalog.results(query: "", recent: typing.recent), id: \.self) { emoji in
                            Button { typing.chooseEmoji(emoji) } label: {
                                Text(emoji).font(.system(size: 31))
                                    .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
                            }
                        }
                    }.padding(.horizontal, 5)
                }
                .tag(Typing.Panel.emoji)
                Group {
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
                }.tag(Typing.Panel.me)
                reactionGrid(face: nil).tag(Typing.Panel.retro)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 0) {
                SpecialKey(action: typing.toggleEmoji) { Text("ABC").font(.system(size: 17)) }
                    .frame(width: 58).accessibilityLabel("Letters")
                if model.showsGlobe {
                    SpecialKey(action: model.nextKeyboard) { Image(systemName: "globe") }
                        .frame(width: 46).accessibilityLabel("Next keyboard")
                }
                Text(feedback ?? instruction)
                    .font(.system(size: 14)).multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.82)
                    .frame(maxWidth: .infinity).padding(.horizontal, 4)
                DeleteKey(action: typing.delete).frame(width: 54)
            }
            .frame(height: KeyboardView.rowHeight).padding(.horizontal, 3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .onAppear { if model.hasFullAccess { face = Reactions.face() } }
        .onChange(of: typing.panel) { cancelCopy() }
        .onChange(of: animated) { cancelCopy() }
        .onDisappear { cancelCopy() }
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
                    Button { copy(mood, face: face) } label: {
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
