import XCTest
@testable import speaktype

final class DictationDeliveryTests: XCTestCase {
    func testSavingTheSameRecordingInvalidatesTheDisplayedRow() {
        let checkpoint = HistoryItem(id: UUID(), date: .now, transcript: "", duration: 172.53,
                                     audioFileURL: nil, failureReason: "Recording saved", recordingLanguage: "sv")
        var saved = checkpoint
        saved.transcript = String(repeating: "Sparad text. ", count: 90)
        saved.failureReason = nil
        XCTAssertEqual(saved.id, checkpoint.id)
        XCTAssertFalse(saved == checkpoint)
        var polished = saved
        polished.transcript += "Tack!"
        XCTAssertFalse(saved == polished)
    }

    func testTimeoutAndBrokenResponseAreRetryable() {
        typealias Failure = RemoteTranscriptionClient.ClientError
        XCTAssertTrue(Failure.httpStatus(408).allowsImmediateRetry)
        XCTAssertFalse(Failure.httpStatus(408).allowsBackgroundRetry)
        XCTAssertTrue(Failure.emptyResponse.allowsImmediateRetry)
        XCTAssertFalse(Failure.emptyResponse.allowsBackgroundRetry)
        XCTAssertFalse(Failure.httpStatus(413).allowsBackgroundRetry)
        XCTAssertFalse(Failure.settingsChanged.allowsBackgroundRetry)
    }
}

extension DictationDeliveryTests {
    func testStatusAndActionsFollowTheSavedText() {
        var item = HistoryItem(id: UUID(), date: .now, transcript: "", duration: 172.53,
                               audioFileURL: nil, failureReason: "Recording saved", recordingLanguage: "sv")
        item.prepareForDisplay(audioExists: true)
        XCTAssertEqual(item.recentText(processing: true), "Transcribing…")
        XCTAssertFalse(item.canCopy)
        XCTAssertFalse(item.canRetry(processing: true))
        item.queuedRetry = DictationRetry(route: .init(mode: "remoteOnly", provider: "openRouter", model: "m"), nextAttempt: .now)
        XCTAssertEqual(item.recentText(processing: false), "Waiting to retry")
        XCTAssertTrue(item.canRetry(processing: false))
        item.queuedRetry = nil
        item.failureReason = "Invalid or expired API key."
        XCTAssertEqual(item.recentText(processing: false), item.failureReason)
        item.transcript = "Text available while polishing"
        item.failureReason = nil
        XCTAssertTrue(item.canCopy)
        XCTAssertFalse(item.canRetry(processing: false))
        XCTAssertEqual(item.recentText(processing: true), item.transcript)
    }

    func testRetryRecoversTimeoutAndMalformedResponseButNotSilence() async throws {
        var calls = 0
        let text = try await RemoteTranscriptionClient.retryingUpload(delays: [.zero, .zero]) {
            calls += 1
            if calls == 1 { throw RemoteTranscriptionClient.ClientError.httpStatus(408) }
            if calls == 2 { return Data("broken".utf8) }
            return Data(#"{"text":"Saved"}"#.utf8)
        }
        XCTAssertEqual(text, "Saved")
        XCTAssertEqual(calls, 3)
        let silence = try await RemoteTranscriptionClient.retryingUpload(delays: [.zero]) {
            calls += 1
            return Data(#"{"text":""}"#.utf8)
        }
        XCTAssertEqual(silence, "")
        XCTAssertEqual(calls, 4)
    }

    func testMalformedResponsesStopAndQueuedAttemptsRunOnce() async {
        for delays: [Duration] in [[.zero, .zero], []] {
            var calls = 0
            do {
                _ = try await RemoteTranscriptionClient.retryingUpload(delays: delays) {
                    calls += 1
                    return Data("invalid".utf8)
                }
                XCTFail("Expected failure")
            } catch let error as RemoteTranscriptionClient.ClientError {
                XCTAssertFalse(error.allowsBackgroundRetry)
                XCTAssertEqual(calls, delays.count + 1)
            } catch { XCTFail("Unexpected error") }
        }
    }

    func testRateLimitStopsAndPermanentErrorsDoNotRetry() async {
        typealias Failure = RemoteTranscriptionClient.ClientError
        for (error, expected) in [(Failure.rateLimited, 3), (.unauthorized, 1), (.settingsChanged, 1)] {
            var calls = 0
            do {
                _ = try await RemoteTranscriptionClient.retryingUpload(delays: [.zero, .zero]) {
                    calls += 1
                    throw error
                }
                XCTFail("Expected failure")
            } catch {
                XCTAssertEqual(calls, expected)
            }
        }
    }

    @MainActor
    func testLongDictationReachesAnIsolatedMacTextView() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = ClipboardService(pasteboard: board)
        let text = String(repeating: "Första raden.\nNästa mening. ", count: 42) + "Slut."
        XCTAssertTrue(service.copy(text: text))
        XCTAssertFalse(service.copy(text: ""))
        let field = NSTextView(frame: .init(x: 0, y: 0, width: 400, height: 300))
        field.string = "Utkast "
        let before = field.string
        field.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
        XCTAssertTrue(field.readSelection(from: board, type: .string))
        let result = await ClipboardService.checkDelivery(
            text: text, before: before, pressReturn: false, timeout: .zero,
            read: { field.string }, sendReturn: { XCTFail("Unexpected Return"); return false })
        XCTAssertEqual(result, .pasted)
        XCTAssertEqual(field.string, before + text)
    }

    @MainActor
    func testUnreadableChatCanAcceptPasteWithoutAnErrorOrAutomaticReturn() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = "Hallå hallå, test test."
        let field = NSTextView(frame: .init(x: 0, y: 0, width: 400, height: 100))
        XCTAssertTrue(ClipboardService(pasteboard: board).copy(text: text))
        XCTAssertTrue(field.readSelection(from: board, type: .string))
        XCTAssertEqual(field.string, text)
        // The text is visible, but the chat editor exposes no value via Accessibility.
        for before: String? in [nil, ""] {
            let result = await ClipboardService.checkDelivery(
                text: text, before: before, pressReturn: false, timeout: .zero,
                read: { nil }, sendReturn: { XCTFail("Unexpected Return"); return false })
            XCTAssertEqual(result, .unconfirmed)
        }
        let message = MiniRecorderWindowController.unconfirmedPasteMessage(pressReturn: false)
        XCTAssertEqual(message, "Transcript saved in History")
        XCTAssertFalse(MiniRecorderView.isErrorMessage(message))
        XCTAssertTrue(MiniRecorderView.isErrorMessage("Paste failed. Copy from History."))
        XCTAssertTrue(MiniRecorderWindowController.unconfirmedPasteMessage(pressReturn: true).contains("Not sent"))
    }

    @MainActor
    func testUnknownUnchangedOrUnrelatedEditsCannotSendOrShowSuccess() async {
        for after in [nil, "Utkast", "Utkast med annan text", "Utkast bara slutet"] {
            let result = await ClipboardService.checkDelivery(
                text: "Hela texten, inte bara slutet", before: "Utkast", pressReturn: true, timeout: .zero,
                read: { after }, sendReturn: { XCTFail("Unexpected Return"); return false })
            XCTAssertEqual(result, .unconfirmed)
        }
        XCTAssertFalse(ClipboardService.confirmsInsertion("Utkast", before: "Utkast", after: "Utkast"))
        XCTAssertTrue(ClipboardService.confirmsInsertion("Hej", before: "Hej", after: "Hej Hej"))
    }

    @MainActor
    func testSlowFieldOnlySendsOnceAfterConfirmation() async {
        var reads = 0
        var sends = 0
        let result = await ClipboardService.checkDelivery(
            text: "En ny rad", before: "", pressReturn: true, timeout: .seconds(1),
            read: { reads += 1; return reads == 1 ? "" : "En ny\nrad" },
            sendReturn: { sends += 1; return true })
        XCTAssertEqual(result, .pasted)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(sends, 1)
    }
}
