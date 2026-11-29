import XCTest
@testable import speaktype

final class SendCommandTests: XCTestCase {

    private func assertStrip(_ input: String, _ expected: String, found: Bool = true,
                             file: StaticString = #filePath, line: UInt = #line) {
        let result = SendCommand.strip(input)
        XCTAssertEqual(result.found, found, "found for \"\(input)\"", file: file, line: line)
        XCTAssertEqual(result.text, expected, "text for \"\(input)\"", file: file, line: line)
    }

    func testRemovesSpokenCommandAtTheEnd() {
        assertStrip("Hej, hur mår du? Skicka.", "Hej, hur mår du?")
        assertStrip("Can you check this. Enter.", "Can you check this.")
        assertStrip("hello there send", "hello there")
        assertStrip("hello there, send!", "hello there")
        assertStrip("Fixa buggen nu. Tryck på enter.", "Fixa buggen nu.")
        assertStrip("Ship it. Press Enter", "Ship it.")
        assertStrip("Looks good, send it.", "Looks good")
        assertStrip("Det ser bra ut — skicka det", "Det ser bra ut")
        assertStrip("Line one\nLine two\nEnter", "Line one\nLine two")
    }

    func testOnlyTheCommandLeavesNothing() {
        assertStrip("Skicka.", "")
        assertStrip("  enter ", "")
    }

    func testLeavesOtherTextAlone() {
        assertStrip("Please resend", "Please resend", found: false)
        assertStrip("Vi ses imorgon.", "Vi ses imorgon.", found: false)
        assertStrip("The presenter", "The presenter", found: false)
        assertStrip("Use git-send.", "Use git-send.", found: false)
        assertStrip("run_send", "run_send", found: false)
        assertStrip("Enter the room and sit down.", "Enter the room and sit down.", found: false)
        assertStrip("", "", found: false)
    }
}
