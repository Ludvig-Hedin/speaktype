import CryptoKit
import Foundation

nonisolated struct HumMeetingNote: Codable, Equatable, Sendable {
    var clientId: UUID
    var title: String?
    var transcript: String
    var summary: String?
    var notes: String?
    var createdAt: Int64
    var durationSeconds: Double
    var folder: String?
    var updatedAt: Int64
    var deleted: Bool

    private enum CodingKeys: String, CodingKey {
        case clientId, title, transcript, summary, notes, createdAt, durationSeconds, folder, updatedAt, deleted
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clientId.uuidString.lowercased(), forKey: .clientId)
        try c.encode(title, forKey: .title)
        try c.encode(transcript, forKey: .transcript)
        try c.encode(summary, forKey: .summary)
        try c.encode(notes, forKey: .notes)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(folder, forKey: .folder)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deleted, forKey: .deleted)
    }

    func wins(over other: Self) -> Bool {
        updatedAt > other.updatedAt || (updatedAt == other.updatedAt && deleted && !other.deleted)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func tombstone(id: UUID, createdAt: Int64, updatedAt: Int64) -> Self {
        Self(clientId: id, title: nil, transcript: "", summary: nil, notes: nil,
             createdAt: createdAt, durationSeconds: 0, folder: nil, updatedAt: updatedAt, deleted: true)
    }

    var fitsWireLimits: Bool {
        transcript.utf16.count <= 400_000 && (summary?.utf16.count ?? 0) <= 100_000 &&
            (notes?.utf16.count ?? 0) <= 100_000 && (title?.utf16.count ?? 0) <= 200 &&
            (folder?.utf16.count ?? 0) <= 60 &&
            ((try? JSONEncoder().encode(self).count) ?? .max) <= 750_000
    }

    var contentDigest: Data {
        var value = self
        value.updatedAt = 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: (try? encoder.encode(value)) ?? Data()))
    }
}

nonisolated struct HumMeetingPage: Decodable, Sendable {
    var items: [HumMeetingNote]
    var cursor: String?
}

/// Portable text fields are stored with the history item. Paths stay local.
nonisolated struct HumMeetingDetails: Codable, Equatable {
    var title: String?
    var notes: String?
    var folder: String?
    var updatedAt: Int64?
    var sidecarsReadBefore: Date?
    var account: String?
}

nonisolated struct HumMeetingVersion: Codable, Equatable, Sendable {
    var digest: Data
    var createdAt: Int64
    var updatedAt: Int64
    var deleted: Bool

    init(_ note: HumMeetingNote) {
        digest = note.contentDigest
        createdAt = note.createdAt
        updatedAt = note.updatedAt
        deleted = note.deleted
    }
}

nonisolated enum HumMeetingSync {
    static func read(_ item: HistoryItem) throws -> HumMeetingNote {
        let details = item.meetingDetails
        let directory = item.audioFileURL?.deletingLastPathComponent()
        let createdAt = HumMeetingNote.milliseconds(item.date)
        let summary = try readSidecar("summary.md", in: directory, after: details?.sidecarsReadBefore)
        let notes = try readSidecar("notes.md", in: directory, after: details?.sidecarsReadBefore)
        return HumMeetingNote(
            clientId: item.id, title: details?.title, transcript: item.transcript,
            summary: summary?.text ?? item.summary, notes: notes?.text ?? details?.notes,
            createdAt: createdAt, durationSeconds: item.duration,
            folder: details?.account != nil ? details?.folder : details?.folder ?? directory?.lastPathComponent,
            updatedAt: max(createdAt, details?.updatedAt ?? 0, summary?.updatedAt ?? 0, notes?.updatedAt ?? 0),
            deleted: false)
    }

    private static func readSidecar(_ name: String, in directory: URL?, after cutoff: Date?) throws
        -> (text: String, updatedAt: Int64)? {
        guard let file = directory?.appendingPathComponent(name) else { return nil }
        do {
            let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let cutoff, let modified, modified <= cutoff { return nil }
            let text = try String(contentsOf: file, encoding: .utf8)
            return (text, modified.map(HumMeetingNote.milliseconds) ?? 0)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    static func localNote(_ item: HistoryItem, known: HumMeetingVersion?, now: Int64) throws -> HumMeetingNote {
        var note = try read(item)
        if let known, !known.deleted {
            if note.contentDigest == known.digest {
                note.updatedAt = max(note.updatedAt, known.updatedAt)
            } else if note.updatedAt <= known.updatedAt {
                note.updatedAt = max(known.updatedAt + 1, now)
            }
        }
        return note
    }
}
