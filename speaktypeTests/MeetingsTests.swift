import XCTest
@testable import speaktype

/// Meetings page: saved history keeps loading, meeting details and files stay with the
/// meeting, and calendar events are recognised as meetings. Every store here uses its own
/// temporary folder and UserDefaults suite; nothing touches real app data.
@MainActor
final class MeetingsTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private let suiteName = "com.ludvighedin.speaktype.tests.meetings"

    override func setUp() async throws {
        try await super.setUp()
        XCTAssertTrue(AppStorageIsolation.isRunningTests)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingsTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    // MARK: - Saved history from v1.0.50 still loads

    /// The exact keys Hum v1.0.50 writes: a dictation, a polished one, a failed one with a
    /// queued retry and a meeting. None of the new meeting fields exist yet.
    private static let v1050History = """
        [
          {"id":"6A1B2C3D-0000-4000-8000-000000000001","date":786000000.5,"transcript":"Hej Maja, jag skickar skisserna i kväll.","duration":6.2,
           "audioFileURL":"file:///Users/test/Library/Application%20Support/SpeakType/Recordings/rec-1.wav",
           "modelUsed":"Whisper Large v3 Turbo","transcriptionTime":1.4,"provider":"local","rawTranscript":"hej maja jag skickar skisserna i kväll","polishedTranscript":"Hej Maja, jag skickar skisserna i kväll.","recordingLanguage":"sv"},
          {"id":"6A1B2C3D-0000-4000-8000-000000000002","date":785990000,"transcript":"Quick note about the History search.","duration":11,
           "modelUsed":"openai/gpt-4o-transcribe","transcriptionTime":2.1,"provider":"openRouter","estimatedCostUSD":0.0011,"summary":"A note."},
          {"id":"6A1B2C3D-0000-4000-8000-000000000003","date":785980000,"transcript":"","duration":4,
           "audioFileURL":"file:///Users/test/Library/Application%20Support/SpeakType/Recordings/rec-3.wav",
           "failureReason":"Waiting to retry transcription","recordingLanguage":"auto",
           "queuedRetry":{"route":{"mode":"remoteOnly","provider":"openRouter","model":"openai/gpt-4o-transcribe"},"nextAttempt":785980100,"delay":10}},
          {"id":"6A1B2C3D-0000-4000-8000-000000000004","date":785970000,"transcript":"Okay, let's start with the hour rule.\\nGood.","duration":3120,
           "audioFileURL":"file:///Users/test/Library/Application%20Support/SpeakType/Recordings/Meeting-6A1B2C3D-0000-4000-8000-000000000004/meeting.wav",
           "modelUsed":"Whisper Large v3 Turbo","transcriptionTime":95,"provider":"local","rawTranscript":"Okay, let's start with the hour rule.\\nGood.",
           "recordingLanguage":"en","isMeeting":true,"meetingFrame":49920000}
        ]
        """

    func testHistorySavedByV1050StillDecodes() throws {
        let items = try JSONDecoder().decode([HistoryItem].self, from: Data(Self.v1050History.utf8))
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].transcript, "Hej Maja, jag skickar skisserna i kväll.")
        XCTAssertEqual(items[2].queuedRetry?.delay, 10)
        XCTAssertNil(items[2].queuedRetry?.failedAttempts)
        let meeting = items[3]
        XCTAssertEqual(meeting.isMeeting, true)
        XCTAssertEqual(meeting.meetingFrame, 49_920_000)
        for item in items {
            XCTAssertNil(item.title)
            XCTAssertNil(item.calendarEventID)
            XCTAssertNil(item.attendees)
            XCTAssertNil(item.folder)
        }
    }

    func testHistoryServiceLoadsV1050HistoryAndCheckpoints() async throws {
        // The real load path: the preferences blob plus one meeting checkpoint file.
        let all = try JSONDecoder().decode([HistoryItem].self, from: Data(Self.v1050History.utf8))
        let blob = try JSONEncoder().encode(all.filter { $0.queuedRetry == nil && $0.isMeeting != true })
        let checkpoints = DictationRecoveryStore(directory: folder.appendingPathComponent("checkpoints"))
        try FileManager.default.createDirectory(at: checkpoints.directory, withIntermediateDirectories: true)
        let meetingJSON = try XCTUnwrap(
            (try JSONSerialization.jsonObject(with: Data(Self.v1050History.utf8)) as? [[String: Any]])?.last)
        try JSONSerialization.data(withJSONObject: meetingJSON)
            .write(to: checkpoints.directory.appendingPathComponent("6A1B2C3D-0000-4000-8000-000000000004.json"))

        let historyDefaults = AppStorageIsolation.historyDefaults
        let previous = historyDefaults.data(forKey: "history_items")
        defer { historyDefaults.set(previous, forKey: "history_items") }
        historyDefaults.set(blob, forKey: "history_items")

        let history = HistoryService(store: checkpoints, mixMeeting: { _ in 52 * 60 })
        await history.waitForStartup()
        XCTAssertEqual(history.items.count, 3)
        let store = MeetingStore(history: history, defaults: defaults, root: folder)
        XCTAssertEqual(store.meetings.map(\.id.uuidString), ["6A1B2C3D-0000-4000-8000-000000000004"])
        XCTAssertEqual(store.meetings.first.map(MeetingStore.displayTitle), "Meeting")
    }

    func testNewMeetingFieldsRoundTripAndStayOptional() throws {
        var item = HistoryItem(id: UUID(), date: .now, transcript: "Hello", duration: 60, audioFileURL: nil,
                               isMeeting: true)
        item.title = "Hum Pro pricing"
        item.calendarEventID = "ABC:123"
        item.attendees = ["Anna Sjöberg"]
        item.folder = "Hum"
        let data = try JSONEncoder().encode(item)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["title"] as? String, "Hum Pro pricing")
        XCTAssertEqual(json["attendees"] as? [String], ["Anna Sjöberg"])
        let restored = try JSONDecoder().decode(HistoryItem.self, from: data)
        XCTAssertEqual(restored.title, "Hum Pro pricing")
        XCTAssertEqual(restored.calendarEventID, "ABC:123")
        XCTAssertEqual(restored.attendees, ["Anna Sjöberg"])
        XCTAssertEqual(restored.folder, "Hum")
        // Notes and summaries are files, never part of the history JSON.
        XCTAssertNil(json["notes"])
    }

    // MARK: - MeetingStore

    private func makeStoreWithMeeting(details: MeetingDetails?) async throws -> (MeetingStore, UUID, DictationRecoveryStore) {
        let checkpoints = DictationRecoveryStore(directory: folder.appendingPathComponent("checkpoints-\(UUID())"))
        let history = HistoryService(store: checkpoints, mixMeeting: { _ in 60 })
        await history.waitForStartup()
        let id = UUID()
        let audio = folder.appendingPathComponent("Meeting-\(id.uuidString)/meeting.wav")
        // A recording always has its folder; note files never create one.
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try await history.beginDictation(audioURL: audio, duration: 0, language: "en", processing: false,
                                             meetingID: id, meeting: details)
        history.revealStoppedMeeting(id: id)
        return (MeetingStore(history: history, defaults: defaults, root: folder), id, checkpoints)
    }

    func testCalendarDetailsAreSavedWithTheMeeting() async throws {
        let details = MeetingDetails(title: "Weekly planning", calendarEventID: "EV-1", attendees: ["Sara Holm"])
        let (store, id, checkpoints) = try await makeStoreWithMeeting(details: details)
        XCTAssertEqual(store.meeting(id: id)?.title, "Weekly planning")
        let saved = try XCTUnwrap(checkpoints.load().first { $0.id == id })
        XCTAssertEqual(saved.calendarEventID, "EV-1")
        XCTAssertEqual(saved.attendees, ["Sara Holm"])
    }

    func testRenameAndMoveToFolderPersist() async throws {
        let (store, id, checkpoints) = try await makeStoreWithMeeting(details: nil)
        XCTAssertEqual(store.meeting(id: id).map(MeetingStore.displayTitle), "Meeting")

        await store.rename(id: id, to: "  Kickoff  ")
        await store.move(id: id, toFolder: " Clients ")
        var saved = try XCTUnwrap(checkpoints.load().first { $0.id == id })
        XCTAssertEqual(saved.title, "Kickoff")
        XCTAssertEqual(saved.folder, "Clients")
        XCTAssertEqual(defaults.stringArray(forKey: MeetingStore.foldersKey), ["Clients"])
        XCTAssertEqual(MeetingStore.count(in: "clients", meetings: store.meetings), 1)

        await store.rename(id: id, to: "   ")
        await store.move(id: id, toFolder: nil)
        saved = try XCTUnwrap(checkpoints.load().first { $0.id == id })
        XCTAssertNil(saved.title)
        XCTAssertNil(saved.folder)
    }

    func testFoldersAreTrimmedDeduplicatedAndIncludeMeetingFolders() async throws {
        let (store, _, _) = try await makeStoreWithMeeting(details: nil)
        XCTAssertEqual(store.addFolder("  Hum "), "Hum")
        XCTAssertEqual(store.addFolder("hum"), "Hum")
        XCTAssertNil(store.addFolder("   "))
        XCTAssertEqual(store.folderNames, ["Hum"])

        var stray = HistoryItem(id: UUID(), date: .now, transcript: "x", duration: 1, audioFileURL: nil, isMeeting: true)
        stray.folder = "Interviews"
        XCTAssertEqual(MeetingStore.folders(created: ["Hum"], meetings: [stray]), ["Hum", "Interviews"])

        // A second store on the same suite sees the saved folders.
        let reopened = MeetingStore(history: store.history, defaults: defaults, root: folder)
        XCTAssertEqual(reopened.folderNames, ["Hum"])
    }

    func testUnreadableSummaryIsNeverOverwritten() async throws {
        let (store, id, _) = try await makeStoreWithMeeting(details: nil)
        let url = store.summaryURL(id: id)
        let bad = Data([0xFF, 0xFE, 0x00, 0xD8])  // not UTF-8
        try bad.write(to: url)
        do {
            _ = try await store.loadSummary(id: id)
            XCTFail("An unreadable summary must not load as missing")
        } catch {}
        do {
            try await store.saveSummary("New", id: id)
            XCTFail("Saving over an unreadable summary must fail")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bad)
    }

    func testNotesAndSummaryAreFilesInTheMeetingFolder() async throws {
        let (store, id, _) = try await makeStoreWithMeeting(details: nil)
        let loadedNotes = try await store.loadNotes(id: id)
        let loadedSummary = try await store.loadSummary(id: id)
        XCTAssertEqual(loadedNotes, "")
        XCTAssertNil(loadedSummary)

        try await store.saveNotes("Ask about pricing\nSend the deck", id: id)
        try await store.saveSummary("**Overview**\nShort.", id: id)
        let meetingFolder = folder.appendingPathComponent("Meeting-\(id.uuidString)")
        XCTAssertEqual(store.notesURL(id: id), meetingFolder.appendingPathComponent("notes.md"))
        XCTAssertEqual(try String(contentsOf: meetingFolder.appendingPathComponent("notes.md"), encoding: .utf8),
                       "Ask about pricing\nSend the deck")
        let notesAgain = try await store.loadNotes(id: id)
        let summaryAgain = try await store.loadSummary(id: id)
        XCTAssertEqual(notesAgain, "Ask about pricing\nSend the deck")
        XCTAssertEqual(summaryAgain, "**Overview**\nShort.")
        // Mixing the meeting audio only reads mic/system pieces, never these files.
        let pieces = try FileManager.default.contentsOfDirectory(atPath: meetingFolder.path)
            .filter { $0.range(of: #"^(mic|system)(-[0-9]+)?\.caf$"#, options: .regularExpression) != nil }
        XCTAssertTrue(pieces.isEmpty)
    }

    func testLatestNotesLandLastAndDeleteRemovesTheFolderForGood() async throws {
        let (store, id, _) = try await makeStoreWithMeeting(details: nil)
        let meetingFolder = folder.appendingPathComponent("Meeting-\(id.uuidString)")
        // Queued in call order on one serial queue: the last text wins.
        store.saveNotesInBackground("first", id: id)
        store.saveNotesInBackground("second", id: id)
        try await store.saveNotes("third", id: id)
        let latest = try await store.loadNotes(id: id)
        XCTAssertEqual(latest, "third")

        // A save queued before the delete lands first; the delete then removes the folder.
        store.saveNotesInBackground("before delete", id: id)
        await store.delete(id: id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: meetingFolder.path))

        // After the delete nothing can write, and nothing brings the folder back.
        do {
            try await store.saveNotes("too late", id: id)
            XCTFail("Writing notes for a deleted meeting must fail")
        } catch let error as MeetingStore.FileError {
            XCTAssertEqual(error, .meetingGone)
        }
        store.saveNotesInBackground("too late", id: id)
        store.saveNotesNow("too late", id: id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: meetingFolder.path))
    }

    func testWritesNeverRecreateAMissingFolder() throws {
        let gone = folder.appendingPathComponent("Meeting-\(UUID().uuidString)/notes.md")
        XCTAssertThrowsError(try MeetingStore.writeText("x", to: gone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.deletingLastPathComponent().path))
    }

    func testUnreadableNotesThrowInsteadOfReadingAsEmpty() async throws {
        let (store, id, _) = try await makeStoreWithMeeting(details: nil)
        let notes = store.notesURL(id: id)
        try Data([0xFF, 0xFE, 0xFD, 0x00, 0xC3]).write(to: notes)
        do {
            _ = try await store.loadNotes(id: id)
            XCTFail("Bytes that are not text must not load as empty notes")
        } catch {}
        XCTAssertNil(try MeetingStore.readTextFile(at: folder.appendingPathComponent("missing.md")))
        // The file is untouched.
        XCTAssertEqual(try Data(contentsOf: notes), Data([0xFF, 0xFE, 0xFD, 0x00, 0xC3]))
    }

    func testSearchMatchesTitlesPeopleAndTranscriptIgnoringAccents() {
        var a = HistoryItem(id: UUID(), date: .now, transcript: "Vi pratade om förslaget till Nordljus.",
                            duration: 60, audioFileURL: nil, isMeeting: true)
        a.title = "Kickoff"
        var b = HistoryItem(id: UUID(), date: .now, transcript: "Pricing talk.", duration: 60, audioFileURL: nil,
                            isMeeting: true)
        b.title = "Hum Pro pricing"
        b.attendees = ["Anna Sjöberg"]
        XCTAssertEqual(MeetingStore.search([a, b], query: "forslaget").map(\.id), [a.id])
        XCTAssertEqual(MeetingStore.search([a, b], query: "PRO pricing").map(\.id), [b.id])
        XCTAssertEqual(MeetingStore.search([a, b], query: "sjoberg").map(\.id), [b.id])
        XCTAssertEqual(MeetingStore.search([a, b], query: "  ").count, 2)
        XCTAssertTrue(MeetingStore.search([a, b], query: "zebra").isEmpty)
    }

    func testMarkdownExportHasEverySection() {
        var item = HistoryItem(id: UUID(), date: .now, transcript: "First part.\n\nSecond part.", duration: 52 * 60,
                               audioFileURL: nil, isMeeting: true)
        item.title = "Hum Pro pricing"
        item.attendees = ["Anna Sjöberg"]
        let markdown = MeetingStore.markdown(for: item, summary: "Short summary.", notes: "My note")
        XCTAssertTrue(markdown.hasPrefix("# Hum Pro pricing\n"))
        XCTAssertTrue(markdown.contains("52 min"))
        XCTAssertTrue(markdown.contains("People: Anna Sjöberg"))
        XCTAssertTrue(markdown.contains("## Summary\n\nShort summary."))
        XCTAssertTrue(markdown.contains("## My notes\n\nMy note"))
        XCTAssertTrue(markdown.contains("## Transcript\n\nFirst part.\n\nSecond part."))
        XCTAssertFalse(MeetingStore.markdown(for: item, summary: nil, notes: "  ").contains("## My notes"))
        XCTAssertEqual(MeetingStore.durationLabel(20), "under 1 min")
        XCTAssertEqual(MeetingStore.durationLabel(65 * 60), "1 h 5 min")
    }

    func testDayGroupsAreUniqueEvenWhenItemsAreOutOfOrder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 10)))
        let dates = [day, day.addingTimeInterval(86_400), day.addingTimeInterval(3_600)]
        let groups = MeetingFormat.groupedByDay(dates, date: { $0 }, calendar: calendar)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(Set(groups.map(\.id)).count, 2)
        XCTAssertEqual(groups[0].items, [day, day.addingTimeInterval(3_600)])
    }

    // MARK: - Calendar

    func testMeetingLinksAreFoundInLocationNotesAndURL() {
        let meet = CalendarService.meetingLink(in: [nil, "Room 4", "Join: https://meet.google.com/abc-defg-hij."])
        XCTAssertEqual(meet?.absoluteString, "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(meet.flatMap(MeetingApp.init(link:)), .googleMeet)

        let zoom = CalendarService.meetingLink(in: ["https://us02web.zoom.us/j/81234567890?pwd=x"])
        XCTAssertEqual(zoom.flatMap(MeetingApp.init(link:)), .zoom)

        let teams = CalendarService.meetingLink(
            in: ["<https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0>"])
        XCTAssertEqual(teams.flatMap(MeetingApp.init(link:)), .teams)

        XCTAssertNil(CalendarService.meetingLink(in: ["https://example.com/agenda", "https://zoom.us/pricing", nil]))
        XCTAssertNil(CalendarService.meetingLink(in: ["https://meet.google.com/"]))
    }

    func testOnlyEventsWithALinkOrOtherPeopleAreMeetings() {
        XCTAssertTrue(CalendarService.isMeeting(link: URL(string: "https://meet.google.com/abc"), otherAttendees: 0))
        XCTAssertTrue(CalendarService.isMeeting(link: nil, otherAttendees: 2))
        XCTAssertFalse(CalendarService.isMeeting(link: nil, otherAttendees: 0))
        XCTAssertEqual(CalendarService.displayName(name: nil, url: URL(string: "mailto:anna%40polar.sh")), "anna@polar.sh")
        XCTAssertEqual(CalendarService.displayName(name: " Anna ", url: nil), "Anna")
    }

    func testNextMeetingSkipsEndedAndFarAwayMeetings() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func event(_ id: String, start: TimeInterval, minutes: TimeInterval) -> UpcomingMeeting {
            UpcomingMeeting(id: id, eventID: id, title: id, start: now.addingTimeInterval(start),
                            end: now.addingTimeInterval(start + minutes * 60), link: nil, attendees: ["A"])
        }
        let ended = event("ended", start: -3_600, minutes: 30)
        let ongoing = event("ongoing", start: -600, minutes: 30)
        let later = event("later", start: 13 * 3_600, minutes: 30)
        XCTAssertEqual(CalendarService.next(in: [ended, later, ongoing], within: 12 * 3_600, now: now)?.id, "ongoing")
        XCTAssertNil(CalendarService.next(in: [ended, later], within: 12 * 3_600, now: now))
        XCTAssertEqual(CalendarService.next(in: [ended, later], within: 14 * 3_600, now: now)?.id, "later")
        // The meeting being recorded is not "next": the one after it is.
        XCTAssertEqual(CalendarService.next(in: [ongoing, later], within: 14 * 3_600, now: now,
                                            excludingEventID: "ongoing")?.id, "later")
    }

    func testPeopleReadTheSameOnEveryRow() {
        XCTAssertNil(MeetingFormat.people(nil))
        XCTAssertNil(MeetingFormat.people([]))
        XCTAssertEqual(MeetingFormat.people(["Anna Sjöberg"]), "Anna Sjöberg")
        XCTAssertEqual(MeetingFormat.people(["Anna", "Sara"]), "Anna, Sara")
        XCTAssertEqual(MeetingFormat.people(["Anna", "Sara", "Erik"]), "3 people")
    }

    // MARK: - Summary with Ollama

    func testOllamaContextIsSizedToTheTranscriptAndCapped() {
        XCTAssertEqual(OllamaSummary.contextSize(for: "Short meeting."), OllamaSummary.minContext)
        let hour = String(repeating: "word ", count: 9_000)  // about an hour of speech
        let size = OllamaSummary.contextSize(for: hour)
        // Fits the transcript, unless this Mac's cap is smaller (then the text is split).
        if size < OllamaSummary.maxContext {
            XCTAssertGreaterThan(size, OllamaSummary.estimatedTokens(hour))
        }
        XCTAssertEqual(size % 1_024, 0)
        XCTAssertLessThanOrEqual(size, OllamaSummary.maxContext)
        let huge = String(repeating: "word ", count: 100_000)
        XCTAssertEqual(OllamaSummary.contextSize(for: huge), OllamaSummary.maxContext)
    }

    func testLongTranscriptsAreSplitIntoPartsThatFitAndKeepEveryWord() {
        XCTAssertEqual(OllamaSummary.parts("One line.\nTwo lines."), ["One line.\nTwo lines."])
        let lines = (1...50).map { "Line \($0) säger något om mötet." }
        let text = lines.joined(separator: "\n")
        let parts = OllamaSummary.parts(text, maxBytes: 200)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.utf8.count <= 200 })
        XCTAssertEqual(parts.joined(separator: "\n"), text)
        // One long line without breaks still splits, on spaces or inside a long word.
        let long = String(repeating: "ord ", count: 100) + String(repeating: "x", count: 500)
        let split = OllamaSummary.parts(long, maxBytes: 120)
        XCTAssertTrue(split.allSatisfy { $0.utf8.count <= 120 })
        XCTAssertEqual(split.joined(separator: " ").replacingOccurrences(of: " ", with: ""),
                       long.replacingOccurrences(of: " ", with: ""))
    }

    func testOllamaCleanupSummarizesWithOllamaInsteadOfMissingKey() async {
        // Port 9 refuses at once: proves the request went to Ollama without a network call.
        var configuration = WritingPolishConfiguration(
            isEnabled: true, preset: .clean, removeFillers: true, ollamaBaseURL: "http://127.0.0.1:9",
            ollamaModel: "qwen3.5:2b", ollamaTemperature: 0.2, cleanupProvider: .ollama,
            cleanupModelID: CleanupModel.defaultModelID, cleanupRAMThresholdGB: 0)
        do {
            _ = try await TranscriptionFinalizer.summarizeTranscript("Hello there.", configuration: configuration)
            XCTFail("Nothing listens on port 9")
        } catch RemoteCleanupClient.CleanupError.missingKey {
            XCTFail("Ollama cleanup must not report a missing key")
        } catch {
            XCTAssertTrue(error is URLError, "\(error)")
        }

        configuration.ollamaModel = "  "
        do {
            _ = try await TranscriptionFinalizer.summarizeTranscript("Hello there.", configuration: configuration)
            XCTFail("No Ollama model set")
        } catch RemoteCleanupClient.CleanupError.missingKey {
        } catch {
            XCTFail("Expected missingKey, got \(error)")
        }
    }

    func testSummaryMarkdownKeepsBoldButDropsLinks() {
        let text = MeetingDetailView.inlineMarkdown(
            "**Decisions** see [notes](file:///etc/passwd) and [site](https://example.com)")
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil })
        XCTAssertEqual(String(text.characters), "Decisions see notes and site")
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    func testSummaryListMarkersBecomeBullets() {
        let text = MeetingDetailView.inlineMarkdown("Decisions\n- Two Pro hours\n* Keep 90 days\nA - B")
        XCTAssertEqual(String(text.characters), "Decisions\n•  Two Pro hours\n•  Keep 90 days\nA - B")
    }
}
