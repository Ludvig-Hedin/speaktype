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
}
