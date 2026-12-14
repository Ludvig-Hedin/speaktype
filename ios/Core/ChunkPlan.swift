import Foundation

/// Long audio is written down in parts so one failed request never loses a whole meeting.
enum ChunkPlan {
    /// Ten minutes: a part stays well under every provider's upload limit.
    static let partLength: TimeInterval = 600
    /// A last part shorter than this joins the one before it.
    static let shortestTail: TimeInterval = 45
    /// Meetings stop by themselves after three hours.
    static let maxMeeting: TimeInterval = 3 * 60 * 60

    struct Part: Equatable {
        let start: TimeInterval
        let length: TimeInterval
    }

    static func parts(duration: TimeInterval, length: TimeInterval = partLength) -> [Part] {
        guard duration > 0, length > 0 else { return [] }
        var parts: [Part] = []
        var start: TimeInterval = 0
        while start < duration {
            let remaining = duration - start
            parts.append(Part(start: start, length: min(length, remaining)))
            start += length
        }
        if parts.count > 1, let tail = parts.last, tail.length < shortestTail {
            parts.removeLast()
            let previous = parts.removeLast()
            parts.append(Part(start: previous.start, length: previous.length + tail.length))
        }
        return parts
    }

    /// The parts' transcripts as one, a line per part (the Mac keeps paragraphs as lines).
    static func join(_ texts: [String]) -> String {
        texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
