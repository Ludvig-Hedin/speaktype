import PhotosUI
import SwiftUI

struct ReactionSetup: View {
    @State private var choice: PhotosPickerItem?
    @State private var face: Data?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Box(title: "My reactions", footer: error ?? "Hum creates your character on this iPhone. Only the character’s features are saved. Find your reactions under Me on the emoji keyboard.") {
            PhotosPicker(selection: $choice, matching: .images) {
                SettingRow(title: face == nil ? "Choose a selfie" : "Change selfie") {
                    if busy { ProgressView() }
                    else if let face {
                        HStack(spacing: 4) {
                            ForEach(["big-eyes", "laugh", "love"], id: \.self) { mood in
                                ReactionThumbnail(mood: mood, face: face).frame(width: 36, height: 36)
                            }
                        }
                    } else { Image(systemName: "photo").foregroundStyle(Hum.ink2) }
                }
                .contentShape(Rectangle())
            }
            .disabled(busy || SnapshotMode.active)
        }
        .onAppear { face = Reactions.face() }
        .task(id: choice) {
            guard let choice, !SnapshotMode.active else { return }
            busy = true
            error = nil
            defer { busy = false; self.choice = nil }
            do {
                guard let photo = try await choice.loadTransferable(type: Data.self) else {
                    error = "Couldn’t load that photo. Try another selfie."
                    return
                }
                let result = try await Task.detached(priority: .userInitiated) {
                    try SelfieReactions.prepare(photo)
                }.value
                try Task.checkCancellation()
                try Bridge.writeData(result, to: Reactions.key)
                face = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
