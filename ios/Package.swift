// swift-tools-version:5.9
// Hum for iPhone's pure logic (no UI, no audio), so it can be tested on the Mac with
// `cd ios && swift test` while the iOS simulator is not installed. The app compiles the
// same files directly (see project.yml).
import PackageDescription

let package = Package(
    name: "HumCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "HumCore", targets: ["HumCore"])],
    targets: [
        .target(name: "HumCore", path: ".", sources: ["Core", "Shared/TextJoin.swift", "Shared/AutoCorrect.swift",
            "Shared/EmojiCatalog.swift", "Shared/WordPredictions.swift", "Shared/Lexicon.swift", "Shared/SwipeIndex.swift", "Shared/KeyLayout.swift", "Keyboard/KeyPresses.swift", "Keyboard/PredictionInput.swift",
            "Keyboard/KeyAlternatives.swift", "Keyboard/CursorDrag.swift"]),
        .testTarget(name: "HumCoreTests", dependencies: ["HumCore"], path: "Tests/HumCoreTests"),
    ]
)
