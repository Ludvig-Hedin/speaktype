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

    func testOnDeviceNeverFallsBackToCloud() {
        let cloudOnly = RouteAvailability(hasHumCloud: true, keyedProviders: [.openRouter], localModelReady: false)
        XCTAssertNil(RoutePicker.pick(.onDevice, cloudOnly))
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
    func testMeetingAndDeletionHaveTheMacWireShape() throws {
        let item = HistoryItem(kind: .meeting, transcript: "Test", audioFileName: "local.caf")
        for note in [MeetingNote(item), MeetingNote.tombstone(id: item.id, at: Date())] {
            let data = try JSONEncoder().encode(note)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(fields["clientId"] as? String, item.id.uuidString.lowercased())
            for key in ["title", "summary", "notes", "folder"] { XCTAssertTrue(fields[key] is NSNull) }
            XCTAssertNil(fields["audioFileName"])
            XCTAssertEqual(try JSONDecoder().decode(MeetingNote.self, from: data), note)
        }
    }

    func testMacDeletionMatchesPhoneMeetingAndDoesNotBounceBack() {
        let item = HistoryItem(kind: .meeting, transcript: "Test")
        let local = MeetingNote(item)
        let deletedAt = item.date.addingTimeInterval(60)
        let phoneDeletion = MeetingNote.tombstone(id: item.id, at: deletedAt)
        var macDeletion = phoneDeletion
        macDeletion.clientId = item.id.uuidString.lowercased()
        macDeletion.createdAt = local.createdAt
        let plan = SyncMerge.plan(local: [local], remote: [macDeletion])
        XCTAssertEqual(plan.apply, [macDeletion])
        XCTAssertTrue(plan.push.isEmpty)
        XCTAssertEqual(SyncMerge.plan(local: [phoneDeletion], remote: [macDeletion]), SyncMerge.Plan())
    }

    func testOldAndDownloadedDeletionMarksKeepTheNewestTime() {
        let id = "ABCDEF00-0000-4040-8888-0123456789AB"
        let now = Date()
        let marks = SyncMerge.canonicalTombstones([id: now, id.lowercased(): now.addingTimeInterval(-1)])
        XCTAssertEqual(marks, [id.lowercased(): now])
    }

    func testStaleDownloadIsRemovedOnlyForItsAccountWithoutLocalAudio() {
        var item = HistoryItem(kind: .meeting, transcript: "Test")
        let marks = SyncMerge.canonicalTombstones([item.id.uuidString: item.updatedAt])
        func deleted(_ item: HistoryItem) -> Bool {
            SyncMerge.isDeletedDownload(item, accountID: "one", tombstones: marks)
        }
        XCTAssertFalse(deleted(item))
        item.fromSync = true
        item.meetingSyncScope = .account("two")
        XCTAssertFalse(deleted(item))
        item.meetingSyncScope = .account("one")
        XCTAssertTrue(deleted(item))
        item.audioFileName = "local.caf"
        XCTAssertFalse(deleted(item))
        item.audioFileName = nil
        item.updatedAt.addTimeInterval(1)
        XCTAssertFalse(deleted(item))
    }

    func testDownloadedMeetingEditsStayWithTheirAccountAfterReload() throws {
        var item = HistoryItem(kind: .meeting, transcript: "Phone transcript", audioFileName: "audio.caf")
        XCTAssertTrue(item.canSyncMeeting(with: "account-b"))
        var note = MeetingNote(item)
        note.title = "Private title"
        note.notes = "Private notes"
        note.summary = "Private summary"
        note.apply(to: &item, accountID: "account-a")

        let saved = try JSONDecoder().decode(HistoryItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(saved.audioFileName, "audio.caf")
        XCTAssertEqual(saved.transcript, "Phone transcript")
        XCTAssertEqual(saved.notes, "Private notes")
        XCTAssertTrue(saved.canSyncMeeting(with: "account-a"))
        XCTAssertFalse(saved.canSyncMeeting(with: "account-b"))
    }

    func testLegacyMeetingWithoutProvenanceIsLocalOnly() throws {
        var item = HistoryItem(kind: .meeting, audioFileName: "audio.caf")
        item.meetingSyncScope = nil
        let saved = try JSONDecoder().decode(HistoryItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(saved.audioFileName, "audio.caf")
        XCTAssertFalse(saved.canSyncMeeting(with: "account"))
    }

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

final class SettingsSyncTests: XCTestCase {
    func testFirstRoundReplaysAnEditWithANewerStampAndKeepsUnchangedRemoteSettings() {
        let initial: [String: SyncValue] = ["spokenLanguage": .string("sv,en"), "polishEnabled": .bool(false)]
        let local = SettingsSync.stamp(known: SyncDocument(), values: initial, dictionaryText: "", now: 1)
        var remote = SyncDocument()
        remote.settings["spokenLanguage"] = SyncSetting(value: .string("en"), updatedAt: 200)
        remote.settings["polishEnabled"] = SyncSetting(value: .bool(true), updatedAt: 200)
        let merged = SettingsSync.merge(local: local, remote: remote)
        let replayed = SettingsSync.replayEdits(on: merged, from: initial,
                                               to: ["spokenLanguage": .string("sv"), "polishEnabled": .bool(false)],
                                               from: "", to: "", now: 100)
        let outgoing = SettingsSync.outgoing(local: replayed, remote: remote)

        XCTAssertEqual(outgoing.settings, ["spokenLanguage": SyncSetting(value: .string("sv"), updatedAt: 201)])
        XCTAssertEqual(replayed.settings["polishEnabled"], remote.settings["polishEnabled"])
    }

    func testDeletingAWordDuringFirstUploadSendsATombstoneOnRetry() {
        var remote = SyncDocument()
        remote.dictionary = ["Phone": SyncWord(deleted: false, updatedAt: 1),
                             "Mac": SyncWord(deleted: false, updatedAt: 20)]
        let replayed = SettingsSync.replayEdits(on: remote, from: [:], to: [:],
                                               from: "Phone", to: "", now: 30)
        let outgoing = SettingsSync.outgoing(local: replayed, remote: remote)

        XCTAssertEqual(outgoing.dictionary, ["Phone": SyncWord(deleted: true, updatedAt: 30)])
        XCTAssertEqual(SettingsSync.dictionaryText(current: "", merged: replayed), "Mac")
    }

    func testSignOutKeepsLocalWordsAndCaseEdits() {
        let tracked = SettingsSync.downloadedWords(previous: "Phone", applied: "Phone\nACME\nMac", tracked: [])
        XCTAssertEqual(tracked, ["ACME", "Mac"])
        XCTAssertEqual(SettingsSync.removingWords(from: "Phone\nAcme\nMac", matching: tracked), "Phone\nAcme")
        let afterSync = SettingsSync.downloadedWords(previous: "Phone\nAcme\nMac", applied: "Phone\nAcme\nMac",
                                                     tracked: tracked)
        XCTAssertEqual(afterSync, ["Mac"])
    }

    func testUnverifiedLegacyWordsCanStayOnThePhoneThroughAMerge() {
        var remote = SyncDocument()
        remote.dictionary = ["legacy": SyncWord(deleted: true, updatedAt: 20),
                             "Mac": SyncWord(deleted: false, updatedAt: 20)]
        let merged = SettingsSync.dictionaryText(current: "Legacy", merged: remote, keeping: ["Legacy"])
        XCTAssertEqual(merged, "Legacy\nMac")
        XCTAssertEqual(SettingsSync.removingWords(from: merged, matching: ["Legacy"]), "Mac")
    }

    func testStampMarksChangesAndRemovedWords() {
        var known = SyncDocument()
        known.settings["polishEnabled"] = SyncSetting(value: .bool(false), updatedAt: 1)
        known.dictionary["Hum"] = SyncWord(deleted: false, updatedAt: 1)
        known.dictionary["Old"] = SyncWord(deleted: false, updatedAt: 1)
        let doc = SettingsSync.stamp(known: known, values: ["polishEnabled": .bool(true)], dictionaryText: "Hum\nLudvig", now: 50)
        XCTAssertEqual(doc.settings["polishEnabled"], SyncSetting(value: .bool(true), updatedAt: 50))
        XCTAssertEqual(doc.dictionary["Hum"]?.updatedAt, 1)
        XCTAssertEqual(doc.dictionary["Ludvig"], SyncWord(deleted: false, updatedAt: 50))
        XCTAssertEqual(doc.dictionary["Old"], SyncWord(deleted: true, updatedAt: 50))
    }

    func testFirstSyncLetsTheAccountWin() {
        // The first stamp uses time 1, so whatever the Mac saved earlier wins.
        let local = SettingsSync.stamp(known: SyncDocument(), values: ["spokenLanguage": .string("sv,en")], dictionaryText: "Phone", now: 1)
        var remote = SyncDocument()
        remote.settings["spokenLanguage"] = SyncSetting(value: .string("en"), updatedAt: 1_700_000_000_000)
        let merged = SettingsSync.merge(local: local, remote: remote)
        XCTAssertEqual(merged.settings["spokenLanguage"]?.value, .string("en"))
        XCTAssertEqual(SettingsSync.outgoing(local: local, remote: remote).dictionary.keys.sorted(), ["Phone"])
        XCTAssertTrue(SettingsSync.outgoing(local: local, remote: remote).settings.isEmpty)
    }

    func testTieGoesToTheAccountAndWordsIgnoreCapitals() {
        var local = SyncDocument(), remote = SyncDocument()
        local.settings["polishEnabled"] = SyncSetting(value: .bool(true), updatedAt: 5)
        remote.settings["polishEnabled"] = SyncSetting(value: .bool(false), updatedAt: 5)
        local.dictionary["polar"] = SyncWord(deleted: false, updatedAt: 3)
        remote.dictionary["Polar"] = SyncWord(deleted: true, updatedAt: 4)
        let merged = SettingsSync.merge(local: local, remote: remote)
        XCTAssertEqual(merged.settings["polishEnabled"]?.value, .bool(false))
        XCTAssertEqual(merged.dictionary.count, 1)
        XCTAssertEqual(SettingsSync.dictionaryText(current: "polar\nHum", merged: merged), "")
    }

    func testDictionaryTextKeepsOrderAndAddsNewWordsLast() {
        var merged = SyncDocument()
        merged.dictionary = ["Hum": SyncWord(deleted: false, updatedAt: 1), "Ludvig": SyncWord(deleted: false, updatedAt: 1),
                             "Convex": SyncWord(deleted: false, updatedAt: 9)]
        XCTAssertEqual(SettingsSync.dictionaryText(current: "Ludvig\nHum", merged: merged), "Ludvig\nHum\nConvex")
    }

    func testDecodesTheServerShape() throws {
        let json = #"{"settings":{"polishEnabled":{"value":true,"updatedAt":12},"hotkey":{"value":{"preset":"custom","keyCode":3},"updatedAt":4}},"dictionary":{"Hum":{"deleted":false,"updatedAt":2}},"historyEnabled":true,"historyEnabledUpdatedAt":7}"#
        let doc = try JSONDecoder().decode(SyncDocument.self, from: Data(json.utf8))
        XCTAssertEqual(doc.settings["polishEnabled"]?.value, .bool(true))
        XCTAssertEqual(doc.historyEnabled, true)
        XCTAssertEqual(doc.dictionary["Hum"]?.updatedAt, 2)
        if case .object = doc.settings["hotkey"]?.value {} else { XCTFail("hotkey object") }
    }
}
