import XCTest
@testable import speaktype

final class ClipboardServiceTests: XCTestCase {
    
    @MainActor
    func testCopy() {
        let text = "Copied Text Check"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        ClipboardService(pasteboard: pasteboard).copy(text: text)
        
        let copied = pasteboard.string(forType: .string)
        
        XCTAssertEqual(copied, text, "Clipboard content should match copied text")
    }
    
    func testT3DictationNoticeDefaultsOnAndCanBeDisabled() throws {
        let suite = "ClipboardServiceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults === UserDefaults.standard)
        func content(_ text: String, _ bundleID: String?, isDictation: Bool = true) -> String {
            ClipboardService.pasteContent(text, isDictation: isDictation, bundleIdentifier: bundleID, defaults: defaults)
        }
        let text = "Kan du kolla det där?\nVänta, bara på mobilen."
        let t3 = "com.t3tools.t3code"
        let expected = text + " Det här är transkriberat från tal, så enstaka ord kan ha blivit fel."
        XCTAssertEqual(content(text, t3), expected)
        defaults.set(false, forKey: ClipboardService.t3DictationNoticeKey)
        XCTAssertEqual(content(text, t3), text)
        defaults.set(true, forKey: ClipboardService.t3DictationNoticeKey)
        XCTAssertEqual(content(text, t3), expected)
        XCTAssertEqual(content(text, t3, isDictation: false), text)
        for bundleID in [nil, "com.apple.Notes", "com.t3tools.t3code.helper"] {
            XCTAssertEqual(content(text, bundleID), text)
        }
        let english = "Could you check this on the phone, please?"
        let englishNotice = "This was transcribed from speech, so a few words may be wrong."
        XCTAssertEqual(content(english, t3), english + " " + englishNotice)
        for unchanged in ["", "  \n", expected, expected + " ", english + " " + englishNotice] {
            XCTAssertEqual(content(unchanged, t3), unchanged)
        }
        for language in ["sv-SE", "en-US"] {
            let short = ClipboardService.pasteContent(
                "123", isDictation: true, bundleIdentifier: t3, defaults: defaults, preferredLanguage: language)
            XCTAssertEqual(short, language == "sv-SE"
                ? "123 Det här är transkriberat från tal, så enstaka ord kan ha blivit fel."
                : "123 " + englishNotice)
        }
    }

    @MainActor
    func testT3PasteConfirmsTheWholeDictationBeforeReturn() async {
        let original = "Kan du kolla?"
        let content = original + " Det här är transkriberat från tal, så enstaka ord kan ha blivit fel."
        var returns = 0
        for pasted in [original, content] {
            let result = await ClipboardService.checkDelivery(
                text: content, before: "", pressReturn: true, timeout: .zero,
                read: { pasted }, sendReturn: { returns += 1; return true })
            XCTAssertEqual(result, pasted == original ? .unconfirmed : .pasted)
        }
        XCTAssertEqual(returns, 1)
    }

    @MainActor
    func testAppSpecificNoteDoesNotRemainOnTheClipboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = ClipboardService(pasteboard: board)
        for protected in [false, true] {
            let item = NSPasteboardItem()
            item.setString("Before", forType: .string)
            if protected { item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) }
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            let previous = service.snapshot()
            XCTAssertTrue(service.copy(text: "Transcript with a note"))
            service.restore(previous, plainFallback: "Transcript")
            XCTAssertEqual(board.string(forType: .string), protected ? "Transcript" : "Before")
            if protected { XCTAssertNotNil(board.data(forType: .init("org.nspasteboard.TransientType"))) }
        }
    }
}
