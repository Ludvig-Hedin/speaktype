import AVFoundation
import XCTest
@testable import speaktype

/// Regressions found in the 2026-12-02 dictation-flow bug hunt.
final class DictationFlowTests: XCTestCase {

    // MARK: - Polish must not drop content

    private let longRequest = """
        I want the export button on the project page to copy the share link to my clipboard by \
        default, and then show a small toast that says the link was copied. If the project is \
        private, ask before making the link public. Also make the toast disappear after three \
        seconds and keep the old download option in the menu for people who still want the zip \
        file. Check that it works on the phone layout too, and that the button stays the same \
        size as the other buttons in the header.
        """

    private func tokens(_ text: String) -> [String] { WritingPolishService.wordTokens(text) }

    func testCleanupThatDropsAClauseFallsBackToRawText() {
        // The requirement about private projects is gone: a loss, not a cleanup.
        let dropped = longRequest.replacingOccurrences(
            of: "If the project is private, ask before making the link public. ", with: "")
        XCTAssertFalse(WritingPolishService.keepsSpeakersContent(
            rawTokens: tokens(longRequest), cleanTokens: tokens(dropped)))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: longRequest, cleaned: dropped))
    }

    func testCondensedRewriteFallsBackToRawText() {
        let condensed = """
            Make export copy the share link by default with a toast that hides after three seconds; \
            ask first for private projects. Keep the zip download in the menu. Check phone layout \
            and button size.
            """
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: longRequest, cleaned: condensed))
    }

    func testLightCleanupOfLongRequestStillPasses() {
        let raw = "um so " + longRequest.replacingOccurrences(of: "and then show", with: "and then, uh, show")
        XCTAssertTrue(WritingPolishService.keepsSpeakersContent(rawTokens: tokens(raw), cleanTokens: tokens(longRequest)))
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: raw, cleaned: longRequest))
    }

    func testShortSelfCorrectionIsAllowed() {
        let raw = longRequest.replacingOccurrences(
            of: "after three seconds", with: "after two seconds, no wait, after three seconds")
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: raw, cleaned: longRequest))
    }

    func testCloudCleanupAsksForRoomForTheWholeText() {
        let words = Array(repeating: "word", count: 900).joined(separator: " ")
        let body = RemoteCleanupClient.requestBody(
            provider: .openRouter, modelID: CleanupModel.defaultModelID,
            transcript: words, instruction: RemoteCleanupClient.systemPrompt, wrapInTags: true)
        XCTAssertEqual(body["max_tokens"] as? Int, 3_600)
    }

    // MARK: - Background retries

    func testBackgroundRetriesStopAfterALimit() {
        let route = DictationRetryRoute(mode: "remoteOnly", provider: "openRouter", model: "m")
        var retry = DictationRetry(route: route, nextAttempt: .now)
        var scheduled = 0
        while retry.backOff() { scheduled += 1 }
        XCTAssertEqual(scheduled, DictationRetry.maxAttempts - 1)
        XCTAssertLessThanOrEqual(retry.delay, 300)
    }

    func testQueuedRetriesFromOlderVersionsStillLoad() throws {
        let json = #"{"route":{"mode":"remoteOnly","provider":"openRouter","model":"m"},"nextAttempt":0,"delay":40}"#
        let retry = try JSONDecoder().decode(DictationRetry.self, from: Data(json.utf8))
        XCTAssertNil(retry.failedAttempts)
        XCTAssertEqual(retry.delay, 40)
    }

    func testRateLimitIsRetriedInTheBackground() {
        XCTAssertTrue(RemoteTranscriptionClient.ClientError.rateLimited.allowsBackgroundRetry)
        XCTAssertFalse(RemoteTranscriptionClient.ClientError.unauthorized.allowsBackgroundRetry)
    }

    // MARK: - Hotkey

    func testRightOptionUsesItsOwnKeyBit() {
        XCTAssertEqual(HotkeyOption.rightOption.deviceModifierMask, 0x40)
        XCTAssertEqual(HotkeyOption.leftOption.deviceModifierMask, 0x20)
        XCTAssertNil(HotkeyOption.fn.deviceModifierMask)
        // Right Option held while Left Option is released: still pressed. Released while
        // Left Option is held: released, even though the generic Option flag is still set.
        let rightAndLeft = NSEvent.ModifierFlags.option.rawValue | 0x40 | 0x20
        let leftOnly = NSEvent.ModifierFlags.option.rawValue | 0x20
        XCTAssertNotEqual(rightAndLeft & 0x40, 0)
        XCTAssertEqual(leftOnly & 0x40, 0)
    }

    // MARK: - Recording file repair

    func testAudioFromAFailedWriterIsRecovered() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("salvage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("take.wav")

        // One second of a tone, written as a normal WAV.
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: .pcmFormatInt16, interleaved: true)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            for i in 0..<16_000 { buffer.int16ChannelData![0][i] = Int16(8_000 * sin(Double(i) / 10)) }
            try file.write(from: buffer)
        }

        // Break the header the way an unfinished writer leaves it: sizes still zero.
        var bytes = try Data(contentsOf: url)
        let dataRange = bytes.range(of: Data("data".utf8))!
        bytes.replaceSubrange(4..<8, with: Data(count: 4))
        bytes.replaceSubrange(dataRange.upperBound..<dataRange.upperBound + 4, with: Data(count: 4))
        try bytes.write(to: url)
        XCTAssertEqual((try? AVAudioFile(forReading: url))?.length ?? 0, 0)

        XCTAssertEqual(AudioRecordingService.salvageRecording(at: url), url)
        let repaired = try AVAudioFile(forReading: url)
        XCTAssertEqual(repaired.length, 16_000)
    }

    func testNonAudioFileIsNotSalvaged() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).wav")
        try Data(repeating: 7, count: 2_000).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(AudioRecordingService.salvageRecording(at: url))
    }
}
