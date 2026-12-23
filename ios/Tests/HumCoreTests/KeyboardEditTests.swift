import XCTest
@testable import HumCore

final class KeyboardEditTests: XCTestCase {
    func testCompletionKeepsThePrefixAndAppendsOnlyTheMissingLetters() {
        let edit = KeyboardEdit(replacing: "överens", with: "överenskommelse ")
        XCTAssertEqual(edit.deletes, 0)
        XCTAssertEqual(edit.insertion, "kommelse ")
    }

    func testEditAndUndoKeepTheSharedPrefixIncludingCaseAndAccents() {
        for (original, corrected, deletes) in [
            ("Komemr!", "Kommer! ", 4), ("hrj", "hej\n", 2),
            ("Fårga", "Fråga ", 4), ("vägg", "väg ", 1),
            (" jag ", " jag ", 0), ("H", "hej ", 1), ("", "Hello ", 0),
            ("👩‍💻Hej", "👩‍💻Hejsan ", 0), ("a", "ä", 1)
        ] {
            let edit = KeyboardEdit(replacing: original, with: corrected)
            XCTAssertEqual(edit.deletes, deletes)
            XCTAssertEqual(original.dropLast(edit.deletes) + edit.insertion, corrected)
            let undo = KeyboardEdit(replacing: corrected, with: original)
            XCTAssertEqual(corrected.dropLast(undo.deletes) + undo.insertion, original)
        }
    }
}
