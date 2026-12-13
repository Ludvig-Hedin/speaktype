import CryptoKit
import Foundation

/// A meeting's text as it travels between devices (`/v1/sync/meetings`). Never audio.
struct MeetingNote: Codable, Equatable {
    var clientId: String
    var title: String?
    var transcript: String
    var summary: String?
    var notes: String?
    /// Milliseconds since 1970.
    var createdAt: Double
    var durationSeconds: Double
    var folder: String?
    var updatedAt: Double
    var deleted: Bool

    init(_ item: HistoryItem) {
        clientId = item.id.uuidString.lowercased()
        title = item.title
        transcript = item.transcript
        summary = item.summary
        notes = item.notes
        createdAt = (item.date.timeIntervalSince1970 * 1000).rounded()
        durationSeconds = item.duration
        folder = item.folder
        updatedAt = (item.updatedAt.timeIntervalSince1970 * 1000).rounded()
        deleted = false
    }

    // Match the Mac. The server requires every field, including nulls for missing text.
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(clientId, forKey: .clientId)
        try fields.encode(title, forKey: .title)
        try fields.encode(transcript, forKey: .transcript)
        try fields.encode(summary, forKey: .summary)
        try fields.encode(notes, forKey: .notes)
        try fields.encode(createdAt, forKey: .createdAt)
        try fields.encode(durationSeconds, forKey: .durationSeconds)
        try fields.encode(folder, forKey: .folder)
        try fields.encode(updatedAt, forKey: .updatedAt)
        try fields.encode(deleted, forKey: .deleted)
    }

    static func tombstone(id: UUID, at date: Date) -> MeetingNote {
        var note = MeetingNote(HistoryItem(id: id, date: date, kind: .meeting))
        note.updatedAt = (date.timeIntervalSince1970 * 1000).rounded()
        note.deleted = true
        return note
    }

    func apply(to item: inout HistoryItem, accountID: String) {
        item.title = title
        item.transcript = transcript
        item.summary = summary
        item.notes = notes
        item.folder = folder
        item.duration = durationSeconds
        if !transcript.isEmpty { item.failureReason = nil }
        item.updatedAt = Date(timeIntervalSince1970: updatedAt / 1000)
        item.meetingSyncScope = .account(accountID)
    }
}

/// One dictation as it travels (`/v1/sync/history`), the Mac's shape.
struct HistoryNote: Codable, Equatable {
    var clientId: String
    var text: String
    var createdAt: Double
    var appName: String?
    var wordCount: Int
}

enum SyncMerge {
    /// Old iPhone saves used upper-case UUIDs, while downloaded deletions use lower case.
    static func canonicalTombstones(_ dates: [String: Date]) -> [String: Date] {
        Dictionary(dates.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
    }

    /// Older builds could download a deleted meeting again under the lower-case UUID.
    /// Only discard stale text from this account. Never touch a local recording.
    static func isDeletedDownload(_ item: HistoryItem, accountID: String, tombstones: [String: Date]) -> Bool {
        guard item.isMeetingLike, item.fromSync == true, item.meetingSyncScope == .account(accountID),
              item.audioFileName == nil, item.isRecording != true, item.isProcessing != true,
              let deletedAt = tombstones[item.id.uuidString.lowercased()] else { return false }
        return (deletedAt.timeIntervalSince1970 * 1000).rounded() >= (item.updatedAt.timeIntervalSince1970 * 1000).rounded()
    }

    /// True when the remote copy should replace the local one: newer wins, and on a tie a
    /// deletion wins (the same rule as the server).
    static func remoteWins(local: MeetingNote?, remote: MeetingNote) -> Bool {
        guard let local else { return true }
        if remote.updatedAt != local.updatedAt { return remote.updatedAt > local.updatedAt }
        return remote.deleted && !local.deleted
    }

    struct Plan: Equatable {
        /// Remote notes to save or delete here.
        var apply: [MeetingNote] = []
        /// Local notes the server lacks or has older.
        var push: [MeetingNote] = []
    }

    static func plan(local: [MeetingNote], remote: [MeetingNote]) -> Plan {
        let localByID = Dictionary(local.map { ($0.clientId, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        let remoteByID = Dictionary(remote.map { ($0.clientId, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        var plan = Plan()
        for (id, note) in remoteByID.sorted(by: { $0.key < $1.key }) {
            let mine = localByID[id]
            if remoteWins(local: mine, remote: note) {
                // A deletion of something never seen here needs no work.
                if note.deleted && mine == nil { continue }
                if mine != note { plan.apply.append(note) }
            }
        }
        for (id, note) in localByID.sorted(by: { $0.key < $1.key }) {
            guard let theirs = remoteByID[id] else {
                plan.push.append(note)
                continue
            }
            // Only the deletion time survives a reload. The Mac can retain the original creation date.
            if note.deleted && theirs.deleted && note.updatedAt == theirs.updatedAt { continue }
            if !remoteWins(local: note, remote: theirs) && note != theirs { plan.push.append(note) }
        }
        return plan
    }

    /// Dictations the phone has that the server lacks (history only grows; deletes are local).
    static func historyToPush(local: [HistoryNote], remoteIDs: Set<String>) -> [HistoryNote] {
        local.filter { !remoteIDs.contains($0.clientId) }
    }
}

/// Proof key for the sign-in handoff: the app keeps the verifier, the page gets the challenge.
enum PKCE {
    static func verifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
