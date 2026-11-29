import Foundation

/// What happens after a dictation is pasted: nothing, Return when the user ends with a
/// spoken send word ("send", "enter", "skicka"), or Return every time.
enum SendAfterDictation: String, CaseIterable, Identifiable {
    case off
    case voiceCommand
    case always

    static let storageKey = "sendAfterDictation"

    var id: String { rawValue }

    static var current: SendAfterDictation {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .off
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .voiceCommand: "When I say “send”"
        case .always: "Always"
        }
    }

    /// One line under the setting that says what will happen.
    var explanation: String? {
        switch self {
        case .off: nil
        case .voiceCommand: "End with “send”, “enter” or “skicka” and Hum presses Return after pasting."
        case .always: "Hum presses Return after every paste."
        }
    }
}

/// Finds and removes a spoken send command at the end of a transcript.
enum SendCommand {
    /// Longest first, so "press enter" is removed whole instead of leaving "press".
    static let phrases: [String] = [
        "tryck på enter", "tryck enter", "press enter", "hit enter",
        "skicka det", "send it",
        "skicka", "send", "enter", "sänd",
    ]

    /// Trailing characters ignored around the command ("…du? Skicka." → "…du?").
    private static let trailingNoise = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    /// Left dangling once the command is gone ("hello there, send" → "hello there").
    private static let danglingSeparators = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: ",;:-–—"))

    /// The text without its trailing send command, and whether one was found.
    static func strip(_ text: String) -> (text: String, found: Bool) {
        let trimmed = text.trimmingTrailing(trailingNoise)
        for phrase in phrases {
            guard let range = trimmed.range(
                of: phrase, options: [.caseInsensitive, .backwards, .anchored]) else { continue }
            // Whole words only: "resend", "presenter" or "git-send" must not count.
            if range.lowerBound > trimmed.startIndex {
                let before = trimmed[trimmed.index(before: range.lowerBound)]
                if before.isLetter || before.isNumber || "-_/@'’".contains(before) { continue }
            }
            let rest = String(trimmed[..<range.lowerBound]).trimmingTrailing(danglingSeparators)
            return (rest, true)
        }
        return (text, false)
    }
}

private extension String {
    func trimmingTrailing(_ set: CharacterSet) -> String {
        var end = endIndex
        while end > startIndex {
            let previous = index(before: end)
            guard self[previous].unicodeScalars.allSatisfy(set.contains) else { break }
            end = previous
        }
        return String(self[..<end])
    }
}
