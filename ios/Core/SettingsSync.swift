import Foundation

/// A synced setting's value, the wire shape the Mac uses (string, bool, number or object).
indirect enum SyncValue: Codable, Equatable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case object([String: SyncValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        self = .object(try container.decode([String: SyncValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

struct SyncSetting: Codable, Equatable {
    var value: SyncValue
    /// Milliseconds since 1970.
    var updatedAt: Double
}

struct SyncWord: Codable, Equatable {
    var deleted: Bool
    var updatedAt: Double
}

/// `GET /v1/sync`: settings and dictionary, each entry with its own time, plus the account's
/// history switch.
struct SyncDocument: Codable, Equatable {
    var settings: [String: SyncSetting] = [:]
    var dictionary: [String: SyncWord] = [:]
    var historyEnabled: Bool?
    var historyEnabledUpdatedAt: Double?

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settings = (try? container.decodeIfPresent([String: SyncSetting].self, forKey: .settings)) ?? [:]
        dictionary = (try? container.decodeIfPresent([String: SyncWord].self, forKey: .dictionary)) ?? [:]
        historyEnabled = try? container.decodeIfPresent(Bool.self, forKey: .historyEnabled)
        historyEnabledUpdatedAt = try? container.decodeIfPresent(Double.self, forKey: .historyEnabledUpdatedAt)
    }
}

/// The same rules as the Mac (`HumSyncEngine`): per entry the newest wins, a tie goes to the
/// account's copy, and dictionary words are one entry whatever their capitals.
enum SettingsSync {
    /// The settings the iPhone shares with the Mac. Hotkeys and polish styles stay on the Mac.
    static let phoneKeys = ["spokenLanguage", "polishEnabled", "removeFillerWords"]

    static func words(in text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let word = line.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            out.append(word)
        }
        return out
    }

    /// Stamps every local change since `known` with `now`.
    static func stamp(known: SyncDocument, values: [String: SyncValue], dictionaryText: String, now: Double) -> SyncDocument {
        var doc = known
        for (key, value) in values where doc.settings[key]?.value != value {
            doc.settings[key] = SyncSetting(value: value, updatedAt: now)
        }
        let current = words(in: dictionaryText)
        let currentLower = Set(current.map { $0.lowercased() })
        for word in current {
            let existing = doc.dictionary.first { $0.key.lowercased() == word.lowercased() }
            if existing == nil || existing?.value.deleted == true {
                if let existing, existing.key != word { doc.dictionary.removeValue(forKey: existing.key) }
                doc.dictionary[word] = SyncWord(deleted: false, updatedAt: now)
            }
        }
        for (word, entry) in doc.dictionary where !entry.deleted && !currentLower.contains(word.lowercased()) {
            doc.dictionary[word] = SyncWord(deleted: true, updatedAt: now)
        }
        return doc
    }

    static func byWord(_ dictionary: [String: SyncWord]) -> [String: (key: String, entry: SyncWord)] {
        var out: [String: (key: String, entry: SyncWord)] = [:]
        for (key, entry) in dictionary {
            let lower = key.lowercased()
            if let seen = out[lower] {
                let newer = entry.updatedAt > seen.entry.updatedAt
                    || (entry.updatedAt == seen.entry.updatedAt && seen.entry.deleted && !entry.deleted)
                if !newer { continue }
            }
            out[lower] = (key, entry)
        }
        return out
    }

    static func merge(local: SyncDocument, remote: SyncDocument) -> SyncDocument {
        var out = SyncDocument()
        for key in Set(local.settings.keys).union(remote.settings.keys) {
            switch (local.settings[key], remote.settings[key]) {
            case let (mine?, theirs?): out.settings[key] = mine.updatedAt > theirs.updatedAt ? mine : theirs
            case let (mine?, nil): out.settings[key] = mine
            case let (nil, theirs?): out.settings[key] = theirs
            default: break
            }
        }
        let mine = byWord(local.dictionary), theirs = byWord(remote.dictionary)
        for word in Set(mine.keys).union(theirs.keys) {
            switch (mine[word], theirs[word]) {
            case let (a?, b?):
                let winner = a.entry.updatedAt > b.entry.updatedAt ? a : b
                out.dictionary[winner.key] = winner.entry
            case let (a?, nil): out.dictionary[a.key] = a.entry
            case let (nil, b?): out.dictionary[b.key] = b.entry
            default: break
            }
        }
        out.historyEnabled = remote.historyEnabled ?? local.historyEnabled
        out.historyEnabledUpdatedAt = remote.historyEnabledUpdatedAt ?? local.historyEnabledUpdatedAt
        return out
    }

    /// Entries the account lacks or has older.
    static func outgoing(local: SyncDocument, remote: SyncDocument) -> SyncDocument {
        var out = SyncDocument()
        for (key, entry) in local.settings where (remote.settings[key]?.updatedAt ?? -1) < entry.updatedAt {
            out.settings[key] = entry
        }
        let theirs = byWord(remote.dictionary)
        for (lower, mine) in byWord(local.dictionary) where (theirs[lower]?.entry.updatedAt ?? -1) < mine.entry.updatedAt {
            out.dictionary[mine.key] = mine.entry
        }
        return out
    }

    /// The dictionary after a merge: the user's own words keep their order, new words from
    /// other devices go at the end, deleted words go away.
    static func dictionaryText(current: String, merged: SyncDocument) -> String {
        let alive = merged.dictionary.filter { !$0.value.deleted }
        let aliveLower = Set(alive.keys.map { $0.lowercased() })
        var result = words(in: current).filter { aliveLower.contains($0.lowercased()) }
        let present = Set(result.map { $0.lowercased() })
        let added = alive.keys.filter { !present.contains($0.lowercased()) }
            .sorted { (alive[$0]!.updatedAt, $0) < (alive[$1]!.updatedAt, $1) }
        result += added
        return result.joined(separator: "\n")
    }
}
