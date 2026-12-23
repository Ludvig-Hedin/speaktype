import XCTest
@testable import speaktype

@MainActor
final class RenameNoticeTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "RenameNoticeTests-\(UUID().uuidString)"

    override func setUp() async throws { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    func testExistingUsersGetTheNewsUntilTheyCloseIt() {
        defaults.set(true, forKey: "hasCompletedOnboarding")
        XCTAssertTrue(RenameNotice.shouldShow(defaults: defaults))
        XCTAssertTrue(RenameNotice.shouldShow(defaults: defaults), "Quitting without closing it is not seeing it")
        RenameNotice.markSeen(defaults: defaults)
        XCTAssertFalse(RenameNotice.shouldShow(defaults: defaults))
    }

    func testNewUsersNeverGetIt() {
        XCTAssertFalse(RenameNotice.shouldShow(defaults: defaults))
        defaults.set(true, forKey: "hasCompletedOnboarding")  // setup finished later
        XCTAssertFalse(RenameNotice.shouldShow(defaults: defaults))
    }

    /// A window without its final size is centered by its corner, and lands off to the side.
    func testWindowsHaveTheirSizeBeforeTheyAreCentered() {
        XCTAssertEqual(UpdateSheet.makeWindow(RenameNotice(close: {})).frame.width, 400)
        XCTAssertGreaterThan(UpdateSheet.makeWindow(RenameNotice(close: {})).frame.height, 200)
        XCTAssertEqual(
            UpdateSheet.makeWindow(UpdateSheet(update: .mockUpdate)).frame.width, UpdateSheet.width)
    }
}
