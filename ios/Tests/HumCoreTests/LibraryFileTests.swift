import Foundation
import XCTest
@testable import HumCore

final class LibraryFileTests: XCTestCase {
    func testFailedSaveKeepsAudioAndTheNextSaveRemovesIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = LibraryFile(root: root)
        let id = UUID()
        let audio = file.folderURL(id).appendingPathComponent("audio.caf")
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        let recordedBytes = Data([1, 2, 3])
        try recordedBytes.write(to: audio)
        let index = root.appendingPathComponent("library.json")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        let snapshot = LibraryFile.Snapshot(items: [], tombstones: [:])

        XCTAssertThrowsError(try file.write(snapshot, removing: id))
        XCTAssertEqual(try Data(contentsOf: audio), recordedBytes)

        try FileManager.default.removeItem(at: index)
        try file.write(snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
        XCTAssertTrue(try file.load().items.isEmpty)
    }

    func testRecordingCheckpointSurvivesFreshLoad() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var recording = HistoryItem(kind: .meeting, audioFileName: "audio.caf")
        recording.isRecording = true
        try LibraryFile(root: root).write(.init(items: [recording], tombstones: [:]))

        XCTAssertEqual(try LibraryFile(root: root).load().items, [recording])
    }
}
