import Foundation

/// One dictation, meeting or transcribed file. Field names follow the Mac's `HistoryItem`
/// where the two overlap, so sync maps one to one. Audio stays on this iPhone.
struct HistoryItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        /// From the record button or the Hum keyboard.
        case dictation
        /// Recorded in Meetings.
        case meeting
        /// An audio or video file picked or shared into Hum (call recordings, voice memos).
        case file
    }

    enum MeetingSyncScope: Codable, Equatable {
        case device
        case account(String)
    }

    let id: UUID
    let date: Date
    var kind: Kind
    var transcript: String
    var duration: TimeInterval
    var title: String?
    var summary: String?
    var notes: String?
    var folder: String?
    /// Set when transcription failed. The audio is kept so it can be retried.
    var failureReason: String?
    /// The audio file's name inside the item's own folder. Nil once deleted or for synced items.
    var audioFileName: String?
    /// Transcripts of the parts done so far; a retry continues after the last one.
    var partTexts: [String]?
    var partCount: Int?
    /// True while the transcript is being written. Never trusted after a relaunch.
    var isProcessing: Bool?
    /// A meeting being recorded right now. Saved before recording starts, so a meeting is
    /// never lost when iOS closes Hum mid-recording.
    var isRecording: Bool?
    /// Came from another device through sync, so there is no audio here.
    var fromSync: Bool?
    /// Older entries can lack provenance. Keep those meetings on the phone.
    var meetingSyncScope: MeetingSyncScope?
    var updatedAt: Date

    init(id: UUID = UUID(), date: Date = Date(), kind: Kind, transcript: String = "",
         duration: TimeInterval = 0, title: String? = nil, audioFileName: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.transcript = transcript
        self.duration = duration
        self.title = title
        self.audioFileName = audioFileName
        if kind != .dictation { meetingSyncScope = .device }
        updatedAt = date
    }

    func canSyncMeeting(with accountID: String) -> Bool {
        isMeetingLike && (meetingSyncScope == .device || meetingSyncScope == .account(accountID))
    }

    var isMeetingLike: Bool { kind != .dictation }
    var isFailed: Bool { failureReason != nil }
    var hasPartialTranscript: Bool { isFailed && !(partTexts ?? []).isEmpty }

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        return kind == .file ? "Audio file" : "Meeting"
    }

    var wordCount: Int { transcript.split(whereSeparator: \.isWhitespace).count }
}

/// Labels shared by every list and detail page, the same words as the Mac.
enum Labels {
    /// "52 min", "1 h 5 min", "under 1 min".
    static func duration(_ duration: TimeInterval) -> String {
        let minutes = Int((duration / 60).rounded())
        if minutes < 1 { return "under 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// "Today", "Yesterday", then "Tuesday 8 December".
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide)
                                       : .dateTime.day().month(.wide).year())
    }

    /// "Today · 11:00–11:52 · 52 min"
    static func meta(_ item: HistoryItem, now: Date = Date()) -> String {
        var parts = [day(item.date, now: now)]
        if item.duration > 0 {
            parts.append("\(time(item.date))–\(time(item.date.addingTimeInterval(item.duration)))")
            parts.append(duration(item.duration))
        } else {
            parts.append(time(item.date))
        }
        return parts.joined(separator: " · ")
    }

    /// Items grouped by day, newest day first, keeping the given order inside each day.
    static func groupedByDay(_ items: [HistoryItem], now: Date = Date(), calendar: Calendar = .current)
        -> [(day: String, items: [HistoryItem])] {
        var groups: [(day: String, items: [HistoryItem])] = []
        for item in items {
            let label = day(item.date, now: now, calendar: calendar)
            if let last = groups.indices.last, groups[last].day == label {
                groups[last].items.append(item)
            } else {
                groups.append((label, [item]))
            }
        }
        return groups
    }
}
