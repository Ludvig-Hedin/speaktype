#if DEBUG
import SwiftUI
import UIKit

/// `-uiSnapshots`: fills Hum with sample data (in its own folder and preferences), steps
/// through every screen in light and dark, saves PNGs to Documents/Snapshots and quits.
/// Copy them off with `devicectl device copy from --domain-type appDataContainer`.
@MainActor
final class SnapshotDirector {
    static let shared = SnapshotDirector()
    static var isActive: Bool { SnapshotMode.active }

    private var setupComplete = false
    private let now = Date()
    private weak var window: UIWindow?
    private var keyboard: KeyboardViewController?
    private var keyPreview: KeyPreview?

    func applySetup(_ setup: SetupState) {
        setup.setPreview(keyboard: setupComplete, fullAccess: setupComplete, speech: setupComplete)
    }

    func run(router: AppRouter) {
        Task { await runAll(router) }
    }

    private struct Shot {
        let name: String
        let prepare: @MainActor (AppRouter) -> Void
    }

    private func runAll(_ router: AppRouter) async {
        seed()
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Snapshots", isDirectory: true)
        let only = ProcessInfo.processInfo.environment["HUM_SNAPSHOT_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        if only == nil { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("done"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A locked phone stops drawing; keep the screen on until the run is done.
        UIApplication.shared.isIdleTimerDisabled = true

        let meeting = Self.meetingID, processing = Self.processingID, file = Self.fileID, failed = Self.failedID
        let shots: [Shot] = [
            Shot(name: "01-home-setup") { r in self.reset(r, setup: false); r.tab = .home },
            Shot(name: "02-home") { r in self.reset(r, setup: true); r.tab = .home },
            Shot(name: "03-home-recording") { r in
                self.reset(r, setup: true)
                DictationEngine.shared.setPreview(DictationStatus(phase: .recording, startedAt: self.now.addingTimeInterval(-14),
                                                                  expires: .distantFuture, heartbeat: self.now), transcript: nil)
                r.tab = .home
            },
            Shot(name: "04-home-finished") { r in
                self.reset(r, setup: true)
                DictationEngine.shared.setPreview(DictationStatus(phase: .finished, expires: self.now.addingTimeInterval(240),
                                                                  heartbeat: self.now),
                                                  transcript: "Kan du skicka offerten till Sara innan lunch? Hon behöver den till mötet klockan två.")
                r.tab = .home
            },
            Shot(name: "05-history") { r in self.reset(r, setup: true); r.tab = .home; r.homePath = [.history] },
            Shot(name: "06-meetings") { r in self.reset(r, setup: true); r.tab = .meetings },
            Shot(name: "07-meetings-recording") { r in
                self.reset(r, setup: true)
                MeetingRecorder.shared.setPreview(.recording, elapsed: 23 * 60 + 41)
                r.tab = .meetings
            },
            Shot(name: "08-meeting-summary") { r in self.reset(r, setup: true); r.tab = .meetings; r.meetingsPath = [meeting] },
            Shot(name: "09-meeting-processing") { r in
                self.reset(r, setup: true)
                MeetingProcessor.shared.setPreview(processing, done: 2, total: 5)
                r.tab = .meetings; r.meetingsPath = [processing]
            },
            Shot(name: "10-meeting-failed") { r in self.reset(r, setup: true); r.tab = .meetings; r.meetingsPath = [failed] },
            Shot(name: "11-files") { r in self.reset(r, setup: true); r.tab = .files },
            Shot(name: "12-file-transcript") { r in self.reset(r, setup: true); r.tab = .files; r.filesPath = [file] },
            Shot(name: "13-settings-signed-out") { r in self.reset(r, setup: true); r.tab = .settings },
            Shot(name: "14-settings-signed-in") { r in
                self.reset(r, setup: true)
                HumAccount.shared.setPreview(HumMe(email: "ludvig@example.com", plan: "pro",
                                                   usage: .init(usedSeconds: 2520, limitSeconds: 36000, resetsAt: nil),
                                                   notice: nil, syncEnabled: true))
                HumSync.shared.setPreview(.synced(self.now.addingTimeInterval(-120)), history: true)
                AppSettings.shared.route = .humCloud
                r.tab = .settings
            },
            Shot(name: "15-settings-on-device") { r in
                self.reset(r, setup: true)
                AppSettings.shared.route = .onDevice
                LocalWhisper.shared.setPreview(downloaded: [LocalModels.all[0].id], progress: [LocalModels.all[2].id: 0.42])
                r.tab = .settings
            },
            Shot(name: "16-language") { r in self.reset(r, setup: true); r.tab = .settings; r.settingsPath = [.language] },
            Shot(name: "17-dictionary") { r in self.reset(r, setup: true); r.tab = .settings; r.settingsPath = [.dictionary] },
            Shot(name: "18-keyboard") { r in self.reset(r, setup: false); r.tab = .settings; r.settingsPath = [.keyboard] },
            Shot(name: "19-keys-letters") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .once, mode: .idle, micLive: false)
            },
            Shot(name: "20-keys-lowercase-live") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: true)
            },
            Shot(name: "21-keys-numbers") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .numbers, shift: .off, mode: .idle, micLive: true)
            },
            Shot(name: "22-keys-symbols") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .symbols, shift: .off, mode: .idle, micLive: true)
            },
            Shot(name: "23-keys-recording") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .recording(since: self.now.addingTimeInterval(-9)), micLive: true)
            },
            Shot(name: "24-keys-capslock") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .locked, mode: .failed("Hum didn't answer. Tap to try again."), micLive: false)
            },
            Shot(name: "25-keys-emoji") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: true)
                self.keyboard?.typing.panel = .emoji
            },
            Shot(name: "26-keys-me") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: true)
                self.keyboard?.typing.panel = .me
            },
            Shot(name: "27-keys-retro") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: true)
                self.keyboard?.typing.panel = .retro
            },
            Shot(name: "28-keys-search") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: true)
                self.keyboard?.typing.panel = .emoji
                self.keyboard?.typing.searchEmoji()
                self.keyboard?.typing.type("hjärta")
            },
            Shot(name: "29-key-press") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: false)
                self.showPress(holding: false)
            },
            Shot(name: "30-key-accents") { r in
                self.reset(r, setup: true); r.tab = .home
                self.showKeyboard(page: .letters, shift: .off, mode: .idle, micLive: false)
                self.showPress(holding: true)
            },
        ]

        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first else { exit(1) }
        window.isUserInteractionEnabled = false
        self.window = window
        try? await Task.sleep(for: .seconds(1.5))
        for shot in shots where only?.contains(shot.name) ?? true {
            shot.prepare(router)
            for style in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = style
                try? await Task.sleep(for: .milliseconds(1100))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let name = "\(shot.name)-\(style == .dark ? "dark" : "light").png"
                try? image.pngData()?.write(to: folder.appendingPathComponent(name))
            }
        }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("done").path, contents: Data())
        exit(0)
    }

    /// The Hum keyboard drawn at the bottom of the screen, the way it sits under a text field.
    private func showKeyboard(page: Typing.Page, shift: Typing.Shift, mode: KeyboardModel.Mode, micLive: Bool) {
        guard let window else { return }
        // One keyboard for every shot; only its state changes.
        let controller = keyboard ?? {
            let controller = KeyboardViewController()
            controller.loadViewIfNeeded()
            let backdrop = UIView()
            // iOS 26's keyboard sheet, measured from screenshots, with the room iOS keeps above
            // a keyboard's own view.
            backdrop.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
                ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.886, green: 0.89, blue: 0.91, alpha: 1) }
            backdrop.layer.cornerRadius = 28
            backdrop.layer.cornerCurve = .continuous
            backdrop.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            let view = controller.view!
            view.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(view)
            window.addSubview(backdrop)
            NSLayoutConstraint.activate([
                backdrop.leadingAnchor.constraint(equalTo: window.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: window.trailingAnchor),
                backdrop.bottomAnchor.constraint(equalTo: window.bottomAnchor),
                view.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 17),
                view.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor),
            ])
            keyboard = controller
            return controller
        }()
        controller.model.setPreview(mode, micLive: micLive)
        controller.typing.setPreview(page: page, shift: shift)
        controller.view.superview?.isHidden = false
    }

    private func showPress(holding: Bool) {
        guard let surface = keyboard?.view else { return }
        window?.layoutIfNeeded()
        let unit = (surface.bounds.width - 6) / 11
        let key = CGRect(x: 3 + unit * 2, y: 3 + KeyboardView.stripHeight + KeyboardView.rowHeight,
                         width: unit, height: KeyboardView.rowHeight)
        let preview = KeyPreview()
        surface.addSubview(preview)
        preview.show(label: "e", key: key)
        if holding {
            let options = KeyAlternatives.Row(choices: KeyAlternatives.choices(for: "e", uppercase: false),
                                               center: key.midX, available: surface.bounds.width, pitch: unit)
            preview.show(options: options, key: key)
            if let index = options.labels.firstIndex(of: "é") { preview.select(index) }
        }
        keyPreview = preview
    }

    private func hideKeyboard() {
        keyPreview?.removeFromSuperview()
        keyPreview = nil
        keyboard?.view.superview?.isHidden = true
    }

    private func reset(_ router: AppRouter, setup: Bool) {
        hideKeyboard()
        router.homePath = []
        router.meetingsPath = []
        router.filesPath = []
        router.settingsPath = []
        setupComplete = setup
        DictationEngine.shared.setPreview(.off, transcript: nil)
        MeetingRecorder.shared.setPreview(.idle, elapsed: 0)
        MeetingProcessor.shared.setPreview(nil, done: 0, total: 0)
        HumAccount.shared.setPreview(nil)
        HumSync.shared.setPreview(.idle, history: false)
        LocalWhisper.shared.setPreview(downloaded: [], progress: [:])
        AppSettings.shared.route = .ownKey
        AppSettings.shared.language = "sv,en"
        AppSettings.shared.dictionary = "Hum\nLudvig\nE&W\nConvex\nOpenRouter"
        AppSettings.shared.polish = true
        KeyStore.snapshotKeys = setup ? [.openRouter] : []
        SetupStateBox.current?.refresh()
    }

    // MARK: - Sample data

    static let meetingID = UUID(uuidString: "0B5E7A11-0000-4000-8000-000000000001")!
    static let processingID = UUID(uuidString: "0B5E7A11-0000-4000-8000-000000000002")!
    static let fileID = UUID(uuidString: "0B5E7A11-0000-4000-8000-000000000003")!
    static let failedID = UUID(uuidString: "0B5E7A11-0000-4000-8000-000000000004")!

    private func seed() {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        var items: [HistoryItem] = [
            HistoryItem(date: ago(4), kind: .dictation, transcript: "Kan du skicka offerten till Sara innan lunch? Hon behöver den till mötet klockan två.", duration: 6),
            HistoryItem(date: ago(38), kind: .dictation, transcript: "Remind me to book the venue for the launch on Thursday, and check if the projector works.", duration: 5),
            HistoryItem(date: ago(95), kind: .dictation, transcript: "Tack för i går! Jag skickar över skisserna i eftermiddag så kan vi ta det därifrån.", duration: 4),
            HistoryItem(date: ago(60 * 26), kind: .dictation, transcript: "Let's move the design review to Monday. The prototype needs one more round on the onboarding flow.", duration: 7),
            HistoryItem(date: ago(60 * 27), kind: .dictation, transcript: "Köp mjölk, kaffe och batterier till fjärrkontrollen.", duration: 3),
        ]
        let older = [
            "Svara Johan om tiden för workshopen, och be om agendan i förväg.",
            "Can you send me the slides from yesterday before the call?",
            "Boka tvättstugan på torsdag kväll.",
            "The new icons look great, ship them with the next build.",
            "Ring tandläkaren och flytta tiden till nästa vecka.",
            "Add a short line about pricing to the welcome email.",
            "Glöm inte att skicka fakturan till Ferrow innan fredag.",
            "Let's keep the meeting short today, fifteen minutes is enough.",
        ]
        for (index, text) in older.enumerated() {
            items.append(HistoryItem(date: ago(60 * 50 + Double(index) * 30), kind: .dictation, transcript: text, duration: 4))
        }
        var meeting = HistoryItem(id: Self.meetingID, date: ago(140), kind: .meeting, duration: 52 * 60, title: "Veckomöte produkt")
        meeting.transcript = """
        Okej, ska vi börja? Först lanseringen av appen för iPhone. Sara, hur ligger vi till med tangentbordet?
        Tangentbordet fungerar och är installerat på testtelefonerna. Vi behöver bara bestämma texten i inställningarna innan vi skickar det vidare.
        Bra. Then the pricing page. Johan wants to keep sync free and only charge for Hum Cloud, which I agree with.
        Vi bestämmer att synk är gratis. Johan uppdaterar prissidan till fredag.
        """
        meeting.summary = """
        ## Beslut
        - Synk är gratis; bara Hum Cloud kostar.
        - Tangentbordet skickas vidare när texten i inställningarna är klar.

        ## Att göra
        - **Johan:** uppdatera prissidan till fredag.
        - **Sara:** skriva texten för tangentbordets inställningar.
        """
        meeting.notes = "Fråga om lanseringsdatum nästa vecka."
        var processing = HistoryItem(id: Self.processingID, date: ago(12), kind: .meeting, duration: 47 * 60)
        processing.isProcessing = true
        processing.partTexts = ["Välkomna allihop. Idag går vi igenom budgeten för nästa kvartal.",
                                "Marketing wants to double the spend on video, so let's look at what we got from the last campaign."]
        processing.partCount = 5
        var file = HistoryItem(id: Self.fileID, date: ago(60 * 22), kind: .file, duration: 7 * 60 + 12, title: "Samtal med Erik")
        file.transcript = """
        Hej Erik, det är Ludvig. Jag ringer om offerten för hemsidan.
        Ja, hej! Vi har tittat på den och den ser bra ut, men vi skulle vilja lägga till en engelsk version.
        Det går bra. Jag uppdaterar offerten och skickar den i morgon förmiddag.
        """
        file.summary = "Erik godkänner offerten för hemsidan men vill lägga till en engelsk version. Ludvig skickar en uppdaterad offert i morgon förmiddag."
        var failed = HistoryItem(id: Self.failedID, date: ago(60 * 75), kind: .meeting, duration: 18 * 60, title: "Kundmöte Ferrow")
        failed.failureReason = "No internet connection."
        failed.partTexts = ["Vi börjar med en snabb genomgång av förra månadens siffror."]
        failed.partCount = 2
        items += [meeting, processing, file, failed]
        var memo = HistoryItem(date: ago(60 * 48), kind: .file, duration: 95, title: "Röstmemo 14")
        memo.transcript = "Idé till nästa kampanj: korta filmer där folk dikterar i vardagen."
        items.append(memo)
        var synced = HistoryItem(date: ago(60 * 30), kind: .meeting, transcript: "Planning for Q1.", duration: 31 * 60, title: "Q1 planning")
        synced.fromSync = true
        synced.summary = "Agreed on three goals for Q1."
        items.append(synced)
        Library.shared.replaceForSnapshots(items)
    }
}

/// Lets the director refresh the live setup state.
@MainActor
enum SetupStateBox {
    static weak var current: SetupState?
}
#endif
