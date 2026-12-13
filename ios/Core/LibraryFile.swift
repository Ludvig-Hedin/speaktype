import Foundation

/// The library index and its audio cleanup, used on the library's serial save queue after launch.
final class LibraryFile {
    struct Snapshot: Codable {
        var items: [HistoryItem]
        var tombstones: [String: Date]?
        var pendingRemovals: Set<UUID>?
    }

    let root: URL
    private var pendingRemovals: Set<UUID> = []

    init(root: URL) { self.root = root }

    private var indexURL: URL { root.appendingPathComponent("library.json") }

    func folderURL(_ id: UUID) -> URL {
        root.appendingPathComponent("Items", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func load() throws -> Snapshot {
        var snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: indexURL))
        pendingRemovals = (snapshot.pendingRemovals ?? []).filter {
            FileManager.default.fileExists(atPath: folderURL($0).path)
        }
        snapshot.pendingRemovals = pendingRemovals
        return snapshot
    }

    func write(_ snapshot: Snapshot, removing id: UUID? = nil) throws {
        if let id { pendingRemovals.insert(id) }
        pendingRemovals.subtract(snapshot.items.map(\.id))
        var saved = snapshot
        saved.pendingRemovals = pendingRemovals.isEmpty ? nil : pendingRemovals
        let data = try JSONEncoder().encode(saved)
        try data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // Keep failed removals pending too. The index lets launch retry after an interruption.
        for id in pendingRemovals {
            do {
                try FileManager.default.removeItem(at: folderURL(id))
                pendingRemovals.remove(id)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                pendingRemovals.remove(id)
            } catch {}
        }
    }
}
