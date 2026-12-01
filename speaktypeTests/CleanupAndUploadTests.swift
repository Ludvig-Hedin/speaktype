import AVFoundation
import XCTest
@testable import speaktype

final class CleanupAndUploadTests: XCTestCase {

    // MARK: - Answer guard

    func testCleanupGuardRejectsAnswers() {
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(
            raw: "what's the capital of France", cleaned: "Paris"))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(
            raw: "Quickly review the local changes and commit the uncommitted ones please",
            cleaned: String(repeating: "I can't run git commands from here, but here is how. ", count: 6)))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(
            raw: "hello there my friend", cleaned: "<transcript>hello</transcript>"))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: "hej hej hej hej", cleaned: ""))
    }

    func testCleanupGuardAcceptsRealCleanups() {
        // Self-correction halves the length; still a cleanup.
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(
            raw: "ok so um send the the report to Anna no wait to Erik on Tuesday",
            cleaned: "Send the report to Erik on Tuesday."))
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(
            raw: "vad tycker du om det här, är det en bra idé eller inte?",
            cleaned: "Vad tycker du om det här? Är det en bra idé eller inte?"))
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: "Thank you.", cleaned: "Thank you."))
    }

    // A long dictated request to an agent. On 2026-12-01 the cleanup model replied to one like
    // this ("I can't run commands on your Mac…") and the reply was pasted instead of the speech.
    private let longRequest = """
        Figure out the memory usage on this laptop and what is using so much. Right now I have \
        like eight agents running, maybe ten, and that is how many I keep during the evening. \
        I want many agents working at the same time while using as little memory as possible. \
        Are there old processes still running? I want it to be automatic and just work. Can you \
        build a small log so every megabyte is accounted for and we have a history? Maybe it is \
        the servers the agents start, I don't know. Compare my setup with how others do it, do a \
        deep dive locally and on the internet, ask me how I want things, and come up with a plan \
        with some quick fixes and some long term ones. Let's fix this tonight.
        """

    func testCleanupGuardRejectsReplyToLongRequest() {
        let reply = """
            I can't run commands on your Mac or browse the internet from here, so I can't do the \
            local deep dive directly. What I can do is give you a framework, the likely culprits, \
            a plan, and the questions I need answered before we build the tooling.

            **Why your memory disappears**

            1. **Node processes are the main suspect.** Each process loads its own heap and its \
            own copy of dependencies, so ten of them is several gigabytes before any real work.
            2. **Duplicate processes.** Agents often spawn children and don't clean up when a \
            session ends, which is the usual old processes problem.
            """
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: longRequest, cleaned: reply))
        // Same reply without the giveaway phrases or Markdown: caught by word overlap alone.
        let plainReply = """
            Memory disappears mostly because every background tool loads a separate heap and \
            separate dependencies. Orphaned children keep running after sessions end. A watchdog \
            script that samples resident size each minute, flags orphans and writes a rotating \
            file would explain usage. Quitting heavy desktop software also helps. Typical \
            developers running twenty assistants own sixty-four gigabyte machines or rent remote \
            sandboxes, sharing one toolchain rather than spawning full stacks repeatedly.
            """
        XCTAssertFalse(WritingPolishService.keepsSpeakersWords(raw: longRequest, cleaned: plainReply))
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: longRequest, cleaned: plainReply))
    }

    func testCleanupGuardRejectsSwedishReplyAndSummary() {
        let raw = """
            Du behöver inte visa något förut nu, jag vet inte. Se till att alla kommentarerna är \
            lösta och sen visa mig senaste status så att jag kan gå in och kommentera bilderna. \
            Och sen vill jag att du ska komma ihåg att alltid ge mig en ny runda när du har gjort en ändring.
            """
        let reply = """
            Du vill ha tre saker: att alla kommentarer blir lösta, en tydlig statusvy och en ny \
            genomgång varje gång. Jag kan dock inte se tråden eller kommentarerna härifrån.
            """
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: raw, cleaned: reply))
        // A condensed rewrite that drops most of what was said is not a light cleanup either.
        let summary = "Lös alla kommentarer, visa status och ge mig en ny runda efter varje ändring."
        XCTAssertFalse(WritingPolishService.isPlausibleCleanup(raw: raw, cleaned: summary))
    }

    func testCleanupGuardAcceptsLightCleanupOfLongRequest() {
        let cleaned = longRequest
            .replacingOccurrences(of: "like eight agents running, maybe ten,", with: "eight agents running, maybe ten,")
            .replacingOccurrences(of: "I don't know", with: "I don\u{2019}t know")
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: longRequest, cleaned: cleaned))
        // A dictated "I can't" is the speaker's own words and stays allowed.
        let raw = "um so I can't make it tomorrow, uh, can we move the meeting to Friday at ten instead please"
        let fixed = "I can't make it tomorrow. Can we move the meeting to Friday at ten instead, please?"
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(raw: raw, cleaned: fixed))
        let swedish = "öh jag kan inte komma i morgon, kan vi flytta mötet till fredag klockan tio istället"
        XCTAssertTrue(WritingPolishService.isPlausibleCleanup(
            raw: swedish, cleaned: "Jag kan inte komma i morgon. Kan vi flytta mötet till fredag klockan tio istället?"))
    }

    func testCleanupReminderFollowsTranscript() {
        let tagged = RemoteCleanupClient.taggedTranscript("fix the bug please")
        XCTAssertTrue(tagged.hasPrefix("<transcript>\nfix the bug please\n</transcript>"))
        XCTAssertTrue(tagged.hasSuffix(RemoteCleanupClient.cleanupReminder))
        XCTAssertTrue(RemoteCleanupClient.systemPrompt.contains("Make minimal edits"))
    }

    // MARK: - Cleanup catalog

    func testDefaultCleanupModelIsInCatalog() {
        XCTAssertNotNil(CleanupModel.model(id: CleanupModel.defaultModelID))
    }

    func testRetiredCleanupSelectionMovesToDefaultOnce() {
        let suite = "CleanupAndUploadTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("openai/gpt-5.6-luna", forKey: WritingPolishUserDefaults.cleanupModelKey)
        CleanupModel.migrateRetiredSelection(defaults)
        XCTAssertEqual(defaults.string(forKey: WritingPolishUserDefaults.cleanupModelKey),
                       CleanupModel.defaultModelID)

        // A later manual pick of a current model is never overridden.
        defaults.set("anthropic/claude-haiku-5.5", forKey: WritingPolishUserDefaults.cleanupModelKey)
        CleanupModel.migrateRetiredSelection(defaults)
        XCTAssertEqual(defaults.string(forKey: WritingPolishUserDefaults.cleanupModelKey),
                       "anthropic/claude-haiku-5.5")
    }

    func testCleanupPromptWrapsTranscript() {
        XCTAssertTrue(RemoteCleanupClient.systemPrompt.contains("<transcript>"))
        XCTAssertTrue(RemoteCleanupClient.systemPrompt.contains("never translate"))
    }

    // MARK: - Upload compression

    func testUploadEncoderShrinksWav() async throws {
        let wav = try makeToneWav(seconds: 5)
        defer { try? FileManager.default.removeItem(at: wav) }

        let m4a = await AudioUploadEncoder.compressedCopy(of: wav)
        let out = try XCTUnwrap(m4a)
        defer { try? FileManager.default.removeItem(at: out) }

        let wavSize = try XCTUnwrap(try wav.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let m4aSize = try XCTUnwrap(try out.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(m4aSize * 4, wavSize, "AAC upload should be far smaller than the WAV")

        let duration = try await AVURLAsset(url: out).load(.duration).seconds
        XCTAssertEqual(duration, 5, accuracy: 0.3)
    }

    /// Same format the recorder writes: 16 kHz, mono, 16-bit PCM WAV.
    private func makeToneWav(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tone-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                   channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.int16ChannelData![0]
        for i in 0..<Int(frames) {
            samples[i] = Int16(sin(Double(i) * 2 * .pi * 220 / 16_000) * 8_000)
        }
        try file.write(from: buffer)
        return url
    }
}
