import XCTest
@testable import speaktype

@MainActor
final class AutomaticUpdateTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AutomaticUpdateTests-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - Release notes

    func testReleaseNotesLoseListMarksHeadingsAndGitHubLink() {
        let body = """
            ## What's Changed
            - Recorder waveform moves with every microphone
            * **Meetings page.** Your meetings get a page
            -

            Plain line - with a dash
            **Full Changelog**: https://github.com/x/y/compare/v1...v2
            """
        XCTAssertEqual(AppVersion.notes(fromMarkdown: body), [
            "Recorder waveform moves with every microphone",
            "**Meetings page.** Your meetings get a page",
            "Plain line - with a dash",
        ])
        XCTAssertEqual(AppVersion.notes(fromMarkdown: "- One\r\n- Two\r\n"), ["One", "Two"])
        XCTAssertEqual(AppVersion.notes(fromMarkdown: ""), [])
    }

    // MARK: - Reopening quietly

    func testOpensWithoutWindowOnlyOnceAndOnlyRightAfterTheUpdate() {
        let key = "openWithoutWindowAfterUpdate"
        let now = Date()
        XCTAssertFalse(UpdateService.shouldOpenWithoutWindow(defaults: defaults, now: now))

        defaults.set(now.addingTimeInterval(-5), forKey: key)
        XCTAssertTrue(UpdateService.shouldOpenWithoutWindow(defaults: defaults, now: now))
        XCTAssertFalse(UpdateService.shouldOpenWithoutWindow(defaults: defaults, now: now), "used up")

        defaults.set(now.addingTimeInterval(-3600), forKey: key)
        XCTAssertFalse(UpdateService.shouldOpenWithoutWindow(defaults: defaults, now: now), "user opened Hum later")
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testAnUpdateThatNeverGetsAQuietMomentIsOfferedAfterThreeDays() {
        let now = Date()
        func waited(_ version: String, days: Double) -> Bool {
            UpdateService.hasWaitedTooLong(installed: version, defaults: defaults, now: now.addingTimeInterval(days * 86400))
        }
        XCTAssertFalse(waited("1.0.60", days: 0))
        XCTAssertFalse(waited("1.0.60", days: 2))
        XCTAssertTrue(waited("1.0.60", days: 4))
        XCTAssertFalse(waited("1.0.61", days: 4), "a new wait starts once an update was installed")
    }

    // MARK: - Never restart in the middle of work

    func testTrackedWorkIsBusyUntilItsResultHadTimeToSave() async {
        let activity = AppActivity()
        XCTAssertFalse(activity.hasTrackedWork())
        await activity.track {
            XCTAssertTrue(activity.hasTrackedWork(now: .distantFuture), "busy while it runs, however long")
        }
        XCTAssertTrue(activity.hasTrackedWork(), "just finished")
        XCTAssertFalse(activity.hasTrackedWork(now: Date().addingTimeInterval(AppActivity.settleTime + 1)))
    }

    func testFailedWorkStopsCountingToo() async {
        let activity = AppActivity()
        try? await activity.track { throw URLError(.timedOut) }
        XCTAssertFalse(activity.hasTrackedWork(now: Date().addingTimeInterval(AppActivity.settleTime + 1)))
    }

    func testARecordingThatJustStoppedStillCounts() {
        let activity = AppActivity()
        activity.recordingStopped()
        XCTAssertTrue(activity.hasTrackedWork())
    }

    // MARK: - Files

    func testPreparingAnUpdateLeavesTheAppAloneUntilTheSwap() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Staging-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func makeApp(_ path: String, _ text: String) throws -> URL {
            let app = root.appendingPathComponent(path)
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try text.write(to: app.appendingPathComponent("Contents/version"), atomically: true, encoding: .utf8)
            return app
        }
        func version(_ app: URL) throws -> String {
            try String(contentsOf: app.appendingPathComponent("Contents/version"), encoding: .utf8)
        }
        let installed = try makeApp("Applications/Hum.app", "old")
        let download = try makeApp("dmg/Hum.app", "new")

        let staged = try UpdateService.stage(download, nextTo: installed)
        XCTAssertEqual(try version(installed), "old")
        let result = try UpdateService.swapIn(staged, over: installed)
        XCTAssertEqual(try version(result), "new")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Applications").path), ["Hum.app"])
    }

    func testOldDownloadsAreRemovedAndNothingElse() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Downloads-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for name in ["SpeakType-update-1.dmg", "recording.wav", "Other.dmg"] {
            XCTAssertTrue(fm.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data()))
        }
        UpdateService.removeOldDownloads(in: folder)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["Other.dmg", "recording.wav"])
    }

    // MARK: - The real download

    /// Runs the whole install against a published release, into a temp folder. Off by default:
    /// `TEST_RUNNER_HUM_RELEASE_DMG=<url> TEST_RUNNER_HUM_RELEASE_VERSION=<version>`.
    func testPublishedReleaseInstallsIntoATempFolder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["HUM_RELEASE_DMG"], let url = URL(string: address),
              let version = environment["HUM_RELEASE_VERSION"]
        else { throw XCTSkip("Needs a release address") }

        var reports: [(Int64, Int64)] = []
        let dmg = try await UpdateService.download(from: url) { reports.append(($0, $1)) }
        defer { try? FileManager.default.removeItem(at: dmg) }
        XCTAssertGreaterThan(reports.count, 2, "progress moves during the download")

        try UpdateService.verifyDMG(at: dmg)
        let mount = try UpdateService.mountDMG(at: dmg)
        defer { UpdateService.detachDMG(mountPoint: mount) }

        // The same version again must be refused, or Hum would reinstall itself forever.
        XCTAssertThrowsError(try UpdateService.findApp(in: mount, newerThan: version)) {
            guard case UpdateError.notNewer = $0 else { return XCTFail("\($0)") }
        }
        let app = try UpdateService.findApp(in: mount, newerThan: "1.0.0")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutoUpdate-\(UUID().uuidString)/Applications")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Hum.app/Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let installed = try UpdateService.installUpdate(from: app, over: folder.appendingPathComponent("Hum.app"))
        XCTAssertNoThrow(try UpdateService.findApp(in: folder, newerThan: "1.0.0"), "still signed after the swap")
        XCTAssertEqual(NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String, version)
    }

    func testAnAppThatIsNotOursIsRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotOurs-\(UUID().uuidString)")
        let contents = folder.appendingPathComponent("Hum.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let info: NSDictionary = ["CFBundleIdentifier": "com.ludvighedin.speaktype", "CFBundleShortVersionString": "99.0.0"]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertThrowsError(try UpdateService.findApp(in: folder, newerThan: "1.0.0")) {
            guard case UpdateError.invalidAppSignature = $0 else { return XCTFail("\($0)") }
        }
    }
}
