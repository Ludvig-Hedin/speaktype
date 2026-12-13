import XCTest
@testable import HumCore

final class ChunkPlanTests: XCTestCase {
    func testShortAudioIsOnePart() {
        XCTAssertEqual(ChunkPlan.parts(duration: 42), [.init(start: 0, length: 42)])
    }

    func testLongMeetingSplitsIntoTenMinuteParts() {
        let parts = ChunkPlan.parts(duration: 25 * 60)
        XCTAssertEqual(parts.map(\.start), [0, 600, 1200])
        XCTAssertEqual(parts.last?.length, 300)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.length }, 25 * 60)
    }

    func testTinyTailJoinsThePartBefore() {
        let parts = ChunkPlan.parts(duration: 1200 + 20)
        XCTAssertEqual(parts, [.init(start: 0, length: 600), .init(start: 600, length: 620)])
    }

    func testNothingForSilenceOrZero() {
        XCTAssertTrue(ChunkPlan.parts(duration: 0).isEmpty)
    }

    func testJoinKeepsOneLinePerPartAndDropsEmpty() {
        XCTAssertEqual(ChunkPlan.join([" Hej alla. ", "", "Nästa punkt."]), "Hej alla.\nNästa punkt.")
    }
}

final class RoutePickerTests: XCTestCase {
    func testPreferredRouteWhenItWorks() {
        let available = RouteAvailability(hasHumCloud: true, keyedProviders: [.openRouter], localModelReady: true)
        XCTAssertEqual(RoutePicker.pick(.onDevice, available), .onDevice)
        XCTAssertEqual(RoutePicker.pick(.ownKey, available), .ownKey)
    }

    func testFallsBackToCloudBeforeLocal() {
        let available = RouteAvailability(hasHumCloud: false, keyedProviders: [.groq], localModelReady: true)
        XCTAssertEqual(RoutePicker.pick(.humCloud, available), .ownKey)
        let onlyLocal = RouteAvailability(localModelReady: true)
        XCTAssertEqual(RoutePicker.pick(.humCloud, onlyLocal), .onDevice)
    }

    func testNothingSetUp() {
        XCTAssertNil(RoutePicker.pick(.ownKey, RouteAvailability()))
    }

    func testProviderFallsBackToAnyKey() {
        let available = RouteAvailability(keyedProviders: [.openAI])
        XCTAssertEqual(RoutePicker.provider(.openRouter, available), .openAI)
        XCTAssertEqual(RoutePicker.provider(.openAI, available), .openAI)
    }

    func testRecognisesPastedKeys() {
        XCTAssertEqual(CloudProvider.provider(forKey: "sk-or-v1-" + String(repeating: "a", count: 40)), .openRouter)
        XCTAssertEqual(CloudProvider.provider(forKey: "gsk_" + String(repeating: "b", count: 40)), .groq)
        XCTAssertEqual(CloudProvider.provider(forKey: "sk-proj-" + String(repeating: "c", count: 40)), .openAI)
        XCTAssertNil(CloudProvider.provider(forKey: "hello world this is not a key at all"))
    }
}

final class TranscriptionRequestTests: XCTestCase {
    let audio = Data([1, 2, 3])

    func testOpenRouterSendsJSONWithLanguagesAndWords() throws {
        let request = try TranscriptionRequest.make(provider: .openRouter, bearer: "k", audio: audio, format: "m4a",
                                                    languages: ["sv", "en"], keywords: ["Hum"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "openai/gpt-transcribe")
        let options = ((body["provider"] as? [String: Any])?["options"] as? [String: Any])?["openai"] as? [String: [String]]
        XCTAssertEqual(options?["languages"], ["sv", "en"])
        XCTAssertEqual(options?["keywords"], ["Hum"])
    }

    func testHumCloudUsesTheSameBodyAtItsOwnAddress() throws {
        let relay = URL(string: "https://example.convex.site/v1/transcribe")!
        let request = try TranscriptionRequest.make(provider: .openRouter, url: relay, bearer: "device", audio: audio,
                                                    format: "m4a", languages: [], keywords: [])
        XCTAssertEqual(request.url, relay)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertNil(body["provider"])
    }

    func testGroqGetsMultipartWithOneLanguage() throws {
        let request = try TranscriptionRequest.make(provider: .groq, bearer: "k", audio: audio, format: "m4a",
                                                    languages: ["sv"], keywords: [])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")!.hasPrefix("multipart/form-data"))
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("whisper-large-v3-turbo"))
        XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nsv"))
    }

    func testReadsText() {
        XCTAssertEqual(TranscriptionRequest.text(from: Data(#"{"text":" hej "}"#.utf8)), "hej")
        XCTAssertNil(TranscriptionRequest.text(from: Data("{}".utf8)))
    }

    func testDictionaryAndLanguages() {
        XCTAssertEqual(DictationHints.keywords(in: "Hum\nhum\n\n<bad>\nLudvig"), ["Hum", "Ludvig"])
        XCTAssertEqual(DictationHints.languages("sv,en"), ["sv", "en"])
        XCTAssertEqual(DictationHints.languages("sv-en"), ["sv", "en"])
        XCTAssertEqual(DictationHints.languages(""), [])
    }
}

final class SyncMergeTests: XCTestCase {
    func note(_ id: String, _ updated: Double, deleted: Bool = false, title: String? = nil) -> MeetingNote {
        var note = MeetingNote(HistoryItem(id: UUID(), date: Date(timeIntervalSince1970: 0), kind: .meeting))
        note.clientId = id
        note.updatedAt = updated
        note.deleted = deleted
        note.title = title
        return note
    }

    func testNewerWinsBothWays() {
        let plan = SyncMerge.plan(local: [note("a", 5, title: "mine"), note("b", 1)],
                                  remote: [note("a", 3), note("b", 9, title: "theirs")])
        XCTAssertEqual(plan.apply.map(\.clientId), ["b"])
        XCTAssertEqual(plan.push.map(\.clientId), ["a"])
    }

    func testDeletionWinsATie() {
        XCTAssertTrue(SyncMerge.remoteWins(local: note("a", 5), remote: note("a", 5, deleted: true)))
        XCTAssertFalse(SyncMerge.remoteWins(local: note("a", 5, deleted: true), remote: note("a", 5)))
    }

    func testUnknownTombstoneNeedsNoWork() {
        let plan = SyncMerge.plan(local: [], remote: [note("gone", 4, deleted: true)])
        XCTAssertEqual(plan, SyncMerge.Plan())
    }

    func testLocalOnlyIsPushedAndEqualIsLeftAlone() {
        let same = note("s", 2)
        let plan = SyncMerge.plan(local: [same, note("new", 1)], remote: [same])
        XCTAssertEqual(plan.push.map(\.clientId), ["new"])
        XCTAssertTrue(plan.apply.isEmpty)
    }

    func testHistoryPushSkipsWhatTheServerHas() {
        let local = [HistoryNote(clientId: "1", text: "a", createdAt: 0, appName: nil, wordCount: 1),
                     HistoryNote(clientId: "2", text: "b", createdAt: 0, appName: nil, wordCount: 1)]
        XCTAssertEqual(SyncMerge.historyToPush(local: local, remoteIDs: ["1"]).map(\.clientId), ["2"])
    }

    func testPKCEChallengeIsTheS256OfTheVerifier() {
        // Same as `printf %s <verifier> | openssl dgst -sha256 -binary | base64url` and the server's digest().
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mJ92K9pdy7lLz1bF6U3o1jM2Y4Gq0E"),
                       "NG1uTwDNGIMAPoQ-KqXp39D_79WsFvgRJwfalcQjpHg")
        XCTAssertEqual(PKCE.verifier().count, 43)
    }
}

final class LabelsTests: XCTestCase {
    func testDurations() {
        XCTAssertEqual(Labels.duration(20), "under 1 min")
        XCTAssertEqual(Labels.duration(52 * 60), "52 min")
        XCTAssertEqual(Labels.duration(65 * 60), "1 h 5 min")
        XCTAssertEqual(Labels.duration(120 * 60), "2 h")
    }

    func testDayGroups() {
        let now = Date()
        let items = [HistoryItem(date: now, kind: .dictation), HistoryItem(date: now.addingTimeInterval(-60), kind: .dictation),
                     HistoryItem(date: now.addingTimeInterval(-86_400), kind: .dictation)]
        let groups = Labels.groupedByDay(items, now: now)
        XCTAssertEqual(groups.map(\.day), ["Today", "Yesterday"])
        XCTAssertEqual(groups[0].items.count, 2)
    }

    func testTitles() {
        XCTAssertEqual(HistoryItem(kind: .meeting).displayTitle, "Meeting")
        XCTAssertEqual(HistoryItem(kind: .file).displayTitle, "Audio file")
        XCTAssertEqual(HistoryItem(kind: .meeting, title: " Planning ").displayTitle, "Planning")
    }
}

final class TextJoinTests: XCTestCase {
    func testSpacing() {
        XCTAssertEqual(TextJoin.insertion(for: "world", before: "Hello"), " world")
        XCTAssertEqual(TextJoin.insertion(for: "world", before: "Hello "), "world")
        XCTAssertEqual(TextJoin.insertion(for: ", then", before: "Hello"), ", then")
        XCTAssertEqual(TextJoin.insertion(for: "quote", before: "He said \""), "quote")
        XCTAssertEqual(TextJoin.insertion(for: "x", before: nil), "x")
    }
}
