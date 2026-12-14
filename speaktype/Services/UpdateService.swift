import AppKit
import Combine
import Foundation

/// Service to check for app updates and manage update preferences
class UpdateService: ObservableObject {
    static let shared = UpdateService()

    @Published var availableUpdate: AppVersion?
    @Published var isCheckingForUpdates = false
    @Published var lastCheckDate: Date?
    @Published var manualCheckMessage: String?

    // Install progress state
    @Published var isInstalling = false
    @Published var installProgress: Double = 0  // 0.0 – 1.0
    @Published var installPhase: String = ""
    @Published var installStatus: String = ""  // human-readable status
    @Published var installError: String?

    // Publisher to request UI display (e.g. show update window)
    let showUpdateWindowPublisher = PassthroughSubject<AppVersion, Never>()

    // User Defaults keys
    private let lastCheckDateKey = "lastUpdateCheckDate"
    private let skippedVersionKey = "skippedVersion"
    private let autoUpdateKey = "autoUpdate"
    private var manualCheckRequested = false
    private let lastReminderDateKey = "lastUpdateReminderDate"

    /// "Install updates automatically" in Settings and the update window. Off until chosen.
    static let autoInstallKey = "autoInstallUpdates"
    private static let waitingVersionKey = "automaticInstallWaitingVersion"
    private static let waitingSinceKey = "automaticInstallWaitingSince"
    private static let openWithoutWindowKey = "openWithoutWindowAfterUpdate"
    /// An update downloaded in the background, waiting for a moment when Hum is not in use.
    private var downloadedUpdate: (version: String, dmg: URL)?
    private var isDownloadingInBackground = false
    private var nextBackgroundTry = Date.distantPast
    /// How often each version failed to install by itself. After two the user gets the window.
    private var automaticInstallFailures: [String: Int] = [:]

    private init() {
        loadLastCheckDate()
    }

    // MARK: - Update Checking

    /// Check for updates from server
    func checkForUpdates(silent: Bool = false) async {
        if !silent {
            manualCheckMessage = nil
            manualCheckRequested = true
        }
        guard !isCheckingForUpdates else { return }

        isCheckingForUpdates = true
        defer {
            isCheckingForUpdates = false
            manualCheckRequested = false
        }

        do {
            var request = URLRequest(url: UpdateConfiguration.latestReleaseAPIURL)
            request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
            request.setValue("SpeakType/\(AppVersion.currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard release.assets.contains(where: { $0.name.lowercased().hasSuffix(".dmg") }) else {
                throw URLError(.fileDoesNotExist)
            }
            let releaseVersion = AppVersion(from: release)
            let currentVersion = AppVersion.currentVersion

            await MainActor.run {
                let manual = self.manualCheckRequested
                if AppVersion.isNewerVersion(releaseVersion.version, than: currentVersion) {
                    let skipped = self.isVersionSkipped(releaseVersion.version)
                    if manual || !skipped {
                        self.availableUpdate = releaseVersion
                        // Silent checks only raise the window on the reminder schedule so
                        // users aren’t nagged on every launch; manual “Check for Updates” always prompts.
                        if !manual {
                            if self.installsAutomatically(releaseVersion.version),
                               !Self.hasWaitedTooLong() {
                                // Nothing to ask: it installs when Hum is not in use.
                            } else if self.shouldShowReminder() {
                                self.showUpdateWindowPublisher.send(releaseVersion)
                            }
                        } else {
                            self.showUpdateWindowPublisher.send(releaseVersion)
                        }
                    } else {
                        self.availableUpdate = nil
                    }
                } else {
                    self.availableUpdate = nil
                    if manual { self.manualCheckMessage = "Hum is up to date." }
                }
                self.lastCheckDate = Date()
                self.saveLastCheckDate()
            }
        } catch {
            print("Failed to check for updates: \(error)")
            if manualCheckRequested { manualCheckMessage = "Could not check for updates. Try again in a moment." }
        }
    }

    /// Check if enough time has passed since last check (24 hours)
    func shouldCheckForUpdates() -> Bool {
        guard let lastCheck = lastCheckDate else { return true }
        return Date().timeIntervalSince(lastCheck) / 3600 >= 24
    }

    /// Check if we should show the reminder (every 24 hours)
    func shouldShowReminder() -> Bool {
        guard availableUpdate != nil else { return false }
        let lastReminder = UserDefaults.standard.object(forKey: lastReminderDateKey) as? Date
        guard let lastReminder else { return true }
        return Date().timeIntervalSince(lastReminder) / 3600 >= 24
    }

    // MARK: - Version Management

    func skipVersion(_ version: String) {
        UserDefaults.standard.set(version, forKey: skippedVersionKey)
        availableUpdate = nil
    }

    private func isVersionSkipped(_ version: String) -> Bool {
        UserDefaults.standard.string(forKey: skippedVersionKey) == version
    }

    func markReminderShown() {
        UserDefaults.standard.set(Date(), forKey: lastReminderDateKey)
    }

    func clearSkippedVersion() {
        UserDefaults.standard.removeObject(forKey: skippedVersionKey)
    }

    // MARK: - Persistence

    private func saveLastCheckDate() {
        if let date = lastCheckDate {
            UserDefaults.standard.set(date, forKey: lastCheckDateKey)
        }
    }

    private func loadLastCheckDate() {
        lastCheckDate = UserDefaults.standard.object(forKey: lastCheckDateKey) as? Date
    }

    // MARK: - Auto Update

    var isAutoUpdateEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: autoUpdateKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoUpdateKey) }
    }

    // MARK: - Update Installation

    /// Download the DMG, mount it, copy the .app over the running installation, and relaunch.
    func installUpdate(url downloadURLString: String) {
        guard let downloadURL = URL(string: downloadURLString) else {
            setError("Invalid download URL.")
            return
        }

        // If the URL isn't a direct asset (falls back to HTML page), open browser instead.
        guard downloadURL.pathExtension == "dmg" else {
            NSWorkspace.shared.open(downloadURL)
            return
        }

        // Claim the install synchronously so a fast double click can't start two.
        guard !isInstalling else { return }
        isInstalling = true
        installProgress = 0
        installPhase = "Downloading"
        installStatus = "Preparing download…"
        installError = nil

        Task {
            do {
                let startedAt = Date()
                let dmgURL = try await Self.download(from: downloadURL) { [weak self] received, total in
                    self?.showDownloadProgress(received: received, total: total, startedAt: startedAt)
                }
                defer { try? FileManager.default.removeItem(at: dmgURL) }
                try await installDownloaded(dmgURL, inBackground: false, mainWindowOpen: true) { [weak self] in
                    // Never cut off someone who is speaking. Writing it out may take a while
                    // too, but not for ever: the user asked for this restart.
                    var deadline = Date().addingTimeInterval(60)
                    while AppActivity.shared.isDictating, Date() < deadline {
                        if AudioRecordingService.shared.isRecordingOrStarting {
                            deadline = Date().addingTimeInterval(60)
                        }
                        self?.installStatus = "Waiting for your dictation to finish…"
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
            } catch {
                setError(error.localizedDescription)
            }
        }
    }

    /// Verifies and installs a downloaded DMG, then quits and reopens Hum. Everything slow
    /// happens before `beforeSwap`, which can wait or throw to call it off; after it the app is
    /// replaced and quits at once. Blocking steps run off the main actor.
    private func installDownloaded(
        _ dmgURL: URL, inBackground: Bool, mainWindowOpen: Bool,
        beforeSwap: () async throws -> Void
    ) async throws {
        installPhase = "Verifying"
        installStatus = "Checking downloaded update…"
        setInstallProgress(0.84)
        try await Task.detached(priority: .userInitiated) { try Self.verifyDMG(at: dmgURL) }.value

        installPhase = "Mounting"
        installStatus = "Opening downloaded update…"
        setInstallProgress(0.9)
        let mountPoint = try await Task.detached(priority: .userInitiated) {
            try Self.mountDMG(at: dmgURL)
        }.value

        installPhase = "Installing"
        installStatus = "Copying new app into place…"
        setInstallProgress(0.95)
        let currentVersion = AppVersion.currentVersion
        let currentApp = URL(fileURLWithPath: Bundle.main.bundlePath)
        let staged = try await Task.detached(priority: .userInitiated) {
            defer { Self.detachDMG(mountPoint: mountPoint) }
            let appInDMG = try Self.findApp(in: mountPoint, newerThan: currentVersion)
            return try Self.stage(appInDMG, nextTo: currentApp)
        }.value
        do {
            try await beforeSwap()
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let installedApp = try await Task.detached(priority: .userInitiated) {
            try Self.swapIn(staged, over: currentApp)
        }.value

        installPhase = "Relaunching"
        installStatus = "Finishing update…"
        setInstallProgress(1)
        if inBackground, !mainWindowOpen {
            UserDefaults.standard.set(Date(), forKey: Self.openWithoutWindowKey)
        }
        relaunch(at: installedApp.path, inBackground: inBackground)
    }

    // MARK: - Automatic installation

    /// Whether Hum installs `version` by itself instead of asking.
    func installsAutomatically(_ version: String) -> Bool {
        isAutoUpdateEnabled && UserDefaults.standard.bool(forKey: Self.autoInstallKey)
            && automaticInstallFailures[version, default: 0] < 2 && !isVersionSkipped(version)
    }

    /// True when this version of Hum has had an update waiting for over three days without a
    /// quiet moment to install it. Then the user is asked after all, instead of silently staying
    /// behind. Counted from the installed version, so frequent releases don't restart the wait.
    static func hasWaitedTooLong(
        installed version: String = AppVersion.currentVersion,
        defaults: UserDefaults = .standard, now: Date = Date()
    ) -> Bool {
        if defaults.string(forKey: waitingVersionKey) == version,
           let since = defaults.object(forKey: waitingSinceKey) as? Date {
            return now.timeIntervalSince(since) > 3 * 24 * 3600
        }
        defaults.set(version, forKey: waitingVersionKey)
        defaults.set(now, forKey: waitingSinceKey)
        return false
    }

    /// Downloads the available update quietly, then installs it once `canRestart` says Hum is
    /// not in use. Called every minute; does nothing unless the user turned this on.
    func runAutomaticInstall(mainWindowOpen: Bool, canRestart: () -> Bool) async {
        guard let update = availableUpdate, installsAutomatically(update.version),
              !isInstalling, !isDownloadingInBackground, Date() >= nextBackgroundTry,
              let url = URL(string: update.downloadURL), url.pathExtension == "dmg"
        else { return }

        if downloadedUpdate?.version != update.version
            || !FileManager.default.fileExists(atPath: downloadedUpdate?.dmg.path ?? "") {
            discardDownloadedUpdate()
            isDownloadingInBackground = true
            defer { isDownloadingInBackground = false }
            do {
                downloadedUpdate = (update.version, try await Self.download(from: url))
            } catch {
                // Offline or a dropped connection: nothing to tell the user, try again later.
                nextBackgroundTry = Date().addingTimeInterval(3600)
                return
            }
        }

        // The download can take a while, so check again right before replacing the app. The
        // user may have skipped the version, turned this off or pressed Install in between.
        guard let dmg = downloadedUpdate?.dmg, !isInstalling,
              availableUpdate?.version == update.version, installsAutomatically(update.version),
              canRestart()
        else { return }
        isInstalling = true
        installProgress = 0
        installError = nil
        do {
            try await installDownloaded(dmg, inBackground: true, mainWindowOpen: mainWindowOpen) {
                // The user came back during those seconds: keep the download for later.
                guard canRestart(), self.installsAutomatically(update.version) else { throw UpdateError.inUse }
            }
            discardDownloadedUpdate()
        } catch UpdateError.inUse {
            resetInstallState()
        } catch {
            AppLogger.error("Automatic update failed", error: error)
            discardDownloadedUpdate()
            automaticInstallFailures[update.version, default: 0] += 1
            if installsAutomatically(update.version) {
                resetInstallState()
                nextBackgroundTry = Date().addingTimeInterval(3600)
            } else {
                setError(error.localizedDescription)
                showUpdateWindowPublisher.send(update)
            }
        }
    }

    /// Downloads that were never installed, e.g. because Hum quit first.
    nonisolated static func removeOldDownloads(
        in folder: URL = FileManager.default.temporaryDirectory, fileManager fm: FileManager = .default
    ) {
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(downloadPrefix) && name.hasSuffix(".dmg") {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    nonisolated private static let downloadPrefix = "SpeakType-update-"

    private func discardDownloadedUpdate() {
        if let dmg = downloadedUpdate?.dmg { try? FileManager.default.removeItem(at: dmg) }
        downloadedUpdate = nil
    }

    /// True once, right after an automatic update that ran while no Hum window was open.
    static func shouldOpenWithoutWindow(defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard let date = defaults.object(forKey: openWithoutWindowKey) as? Date else { return false }
        defaults.removeObject(forKey: openWithoutWindowKey)
        // An old mark means the reopen never happened and the user opened Hum themselves.
        return abs(now.timeIntervalSince(date)) < 60
    }

    // MARK: - Private Helpers

    private func showDownloadProgress(received: Int64, total: Int64, startedAt: Date) {
        guard isInstalling, installPhase == "Downloading", total > 0 else { return }
        let progress = Double(received) / Double(total)
        let elapsed = max(Date().timeIntervalSince(startedAt), 0.1)
        setInstallProgress(progress * 0.8)  // download = 0-80%
        installStatus =
            "\(Self.byteString(received)) of \(Self.byteString(total)) • \(Self.byteString(Int64(Double(received) / elapsed)))/s"
    }

    /// Downloads to a temporary DMG. `onProgress` gets bytes received and expected.
    nonisolated static func download(
        from url: URL,
        onProgress: (@MainActor @Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        let observer = DownloadProgressObserver(onProgress: onProgress)
        let (file, response) = try await URLSession.shared.download(from: url, delegate: observer)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(downloadPrefix)\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: file, to: dest)
        return dest
    }

    nonisolated static func verifyDMG(at dmgURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["verify", dmgURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            throw UpdateError.verificationFailed
        }
    }

    nonisolated static func mountDMG(at dmgURL: URL) throws -> URL {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["attach", dmgURL.path, "-nobrowse", "-readonly", "-plist"]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            throw UpdateError.mountFailed
        }

        let plistData = pipe.fileHandleForReading.readDataToEndOfFile()
        guard
            let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
            let dict = plist as? [String: Any],
            let entities = dict["system-entities"] as? [[String: Any]],
            let mountEntry = entities.first(where: { $0["mount-point"] != nil }),
            let mountPath = mountEntry["mount-point"] as? String
        else {
            throw UpdateError.mountFailed
        }

        return URL(fileURLWithPath: mountPath)
    }

    /// The Hum app in a mounted update: ours, signed by us and newer than the one running.
    /// Without the version check a mislabelled release would reinstall itself over and over.
    nonisolated static func findApp(in mountPoint: URL, newerThan currentVersion: String) throws -> URL {
        let contents = try FileManager.default.contentsOfDirectory(
            at: mountPoint,
            includingPropertiesForKeys: nil
        )
        guard let appURL = contents.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError.appNotFoundInDMG
        }
        guard let bundle = Bundle(url: appURL), bundle.bundleIdentifier == "com.ludvighedin.speaktype" else {
            throw UpdateError.invalidAppSignature
        }

        // Intact, and signed with a certificate Apple issued to this team.
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = [
            "--verify", "--deep", "--strict",
            "-R=anchor apple generic and certificate leaf[subject.OU] = \"XDBG7P4V96\"",
            appURL.path,
        ]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw UpdateError.invalidAppSignature }

        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard AppVersion.isNewerVersion(version, than: currentVersion) else {
            throw UpdateError.notNewer
        }
        return appURL
    }

    /// File name the app should have in Applications. Older installs are called SpeakType.app.
    nonisolated static let appFileName = "Hum.app"

    /// Hidden staging folders an install leaves next to the app if it is interrupted.
    nonisolated static let stagingPrefixes = [".Hum-update-", ".SpeakType-update-"]

    /// Installs `sourceApp` over the app at `destURL` and returns where the app ends up.
    /// The new Contents folder is swapped in with one atomic rename, so the bundle folder stays
    /// the same item on disk and Dock or Finder links to it keep working, even after the rename
    /// to Hum.app. If that swap is not possible (e.g. another user owns the app folder), it
    /// falls back to replacing the whole bundle, as older versions did.
    nonisolated static func installUpdate(
        from sourceApp: URL,
        over destURL: URL,
        fileManager fm: FileManager = .default
    ) throws -> URL {
        try swapIn(stage(sourceApp, nextTo: destURL, fileManager: fm), over: destURL, fileManager: fm)
    }

    /// Copies the new app next to the old one, so the swap itself takes no time.
    nonisolated static func stage(
        _ sourceApp: URL, nextTo destURL: URL, fileManager fm: FileManager = .default
    ) throws -> URL {
        let folder = destURL.deletingLastPathComponent()
        removeStagingLeftovers(in: folder, fileManager: fm)
        let staging = folder.appendingPathComponent(".Hum-update-\(UUID().uuidString).app")
        do {
            try fm.copyItem(at: sourceApp, to: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return staging
    }

    nonisolated static func swapIn(
        _ staging: URL, over destURL: URL, fileManager fm: FileManager = .default
    ) throws -> URL {
        defer { try? fm.removeItem(at: staging) }
        let contents = destURL.appendingPathComponent("Contents")
        let newContents = staging.appendingPathComponent("Contents")
        // After the swap the old contents sit in the staging folder, which `defer` removes.
        if renamex_np(newContents.path, contents.path, UInt32(RENAME_SWAP)) == 0 {
            // The bundle folder keeps its old flags; drop quarantine like a fresh copy would.
            removexattr(destURL.path, "com.apple.quarantine", 0)
        } else {
            let newVersion = bundleVersion(at: staging)
            do {
                _ = try fm.replaceItemAt(
                    destURL,
                    withItemAt: staging,
                    backupItemName: ".Hum-update-backup.app"
                )
            } catch {
                // The new app may be in place even if removing the old copy failed.
                guard newVersion != nil, bundleVersion(at: destURL) == newVersion else { throw error }
            }
        }
        return renamedToCurrentName(destURL, fileManager: fm)
    }

    nonisolated private static func bundleVersion(at app: URL) -> String? {
        let info = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: info) else { return nil }
        let short = dict["CFBundleShortVersionString"] as? String ?? ""
        let build = dict["CFBundleVersion"] as? String ?? ""
        return short.isEmpty && build.isEmpty ? nil : "\(short) (\(build))"
    }

    /// Removes staging folders left by an install that was interrupted (crash, power loss).
    nonisolated static func removeStagingLeftovers(
        in folder: URL,
        fileManager fm: FileManager = .default
    ) {
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where stagingPrefixes.contains(where: name.hasPrefix) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Gives an app in an Applications folder the current file name, so Finder and the Dock
    /// show "Hum". Leaves it as is anywhere else, or if that name is already taken.
    nonisolated static func renamedToCurrentName(
        _ appURL: URL,
        fileManager fm: FileManager = .default
    ) -> URL {
        let folder = appURL.deletingLastPathComponent()
        let target = folder.appendingPathComponent(appFileName)
        guard folder.lastPathComponent == "Applications",
              appURL.lastPathComponent.caseInsensitiveCompare(appFileName) != .orderedSame,
              !fm.fileExists(atPath: target.path)
        else { return appURL }
        do {
            try fm.moveItem(at: appURL, to: target)
            return target
        } catch {
            return appURL
        }
    }

    nonisolated static func detachDMG(mountPoint: URL) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", mountPoint.path, "-force"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    private func relaunch(at bundlePath: String, inBackground: Bool) {
        Self.relaunchAfterExit(at: bundlePath, inBackground: inBackground)
        DispatchQueue.main.async {
            // An open dialog would otherwise refuse the quit and leave the update half done.
            for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
            NSApplication.shared.terminate(nil)
        }
    }

    /// Starts a small shell that waits for this process to exit, then opens `bundlePath`.
    /// `inBackground` opens it without taking focus from the app in front.
    @discardableResult
    nonisolated static func relaunchAfterExit(at bundlePath: String, inBackground: Bool = false) -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        // The path is passed as an argument ($1), never pasted into the script text.
        let script = """
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            open \(inBackground ? "-g " : "")"$1"
            """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "sh", bundlePath]
        do {
            try proc.run()
            return true
        } catch {
            return false
        }
    }

    /// Installs updated by older versions are still called SpeakType.app. On the first launch
    /// of this version, rename the app to Hum.app and reopen it from there. A move keeps the
    /// same item on disk, so the Dock pin follows. Returns true if the app is about to quit.
    nonisolated static func moveToCurrentNameIfNeeded() -> Bool {
        guard !AppStorageIsolation.isRunningTests else { return false }
        let current = Bundle.main.bundleURL
        let renamed = renamedToCurrentName(current)
        guard renamed != current else { return false }
        if relaunchAfterExit(at: renamed.path) { return true }
        // Nothing would reopen the app: undo the rename and keep running from the old path.
        try? FileManager.default.moveItem(at: renamed, to: current)
        return false
    }

    private func setError(_ message: String) {
        resetInstallState()
        installError = message
    }

    #if DEBUG
    /// Snapshot renderer only: show the window while installing or after a failure.
    func showPreview(phase: String = "", status: String = "", progress: Double = 0, error: String? = nil) {
        guard DebugSnapshotRenderer.isActive else { return }
        isInstalling = !phase.isEmpty
        installPhase = phase
        installStatus = status
        installProgress = progress
        installError = error
    }
    #endif

    private func resetInstallState() {
        isInstalling = false
        installPhase = ""
        installStatus = ""
        installProgress = 0
    }

    private func setInstallProgress(_ target: Double) {
        installProgress = min(max(target, installProgress), 1)
    }

    private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Download progress

/// `URLSession.download(from:delegate:)` never calls the byte callbacks, so watch the task's
/// own progress, at most ten times a second.
nonisolated private final class DownloadProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: (@MainActor @Sendable (Int64, Int64) -> Void)?
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?
    private var lastReport = Date.distantPast

    init(onProgress: (@MainActor @Sendable (Int64, Int64) -> Void)?) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let onProgress else { return }
        let watcher = task.progress.observe(\.fractionCompleted) { [weak self, weak task] _, _ in
            guard let self, let task, self.shouldReport() else { return }
            let received = task.countOfBytesReceived
            let total = task.countOfBytesExpectedToReceive
            Task { @MainActor in onProgress(received, total) }
        }
        lock.withLock { observation = watcher }
    }

    private func shouldReport() -> Bool {
        lock.withLock {
            guard Date().timeIntervalSince(lastReport) >= 0.1 else { return false }
            lastReport = Date()
            return true
        }
    }
}

// MARK: - Errors

enum UpdateError: LocalizedError {
    case mountFailed
    case appNotFoundInDMG
    case copyFailed(String)
    case verificationFailed
    case invalidAppSignature
    case notNewer
    case inUse

    var errorDescription: String? {
        switch self {
        case .mountFailed: return "Failed to mount the update disk image."
        case .appNotFoundInDMG: return "Could not find the app inside the downloaded update."
        case .copyFailed(let msg): return "Failed to install: \(msg)"
        case .verificationFailed: return "The downloaded update failed verification."
        case .invalidAppSignature: return "The update is not a valid Hum app."
        case .notNewer: return "You already have this version of Hum."
        case .inUse: return "Hum is in use."
        }
    }
}
