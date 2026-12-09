import AppKit
import Combine
import EventKit
import Foundation

/// Details of a meeting Hum records, taken from the calendar event it was started from.
nonisolated struct MeetingDetails: Equatable, Sendable {
    var title: String?
    var calendarEventID: String?
    var attendees: [String] = []
}

/// The call app a meeting link opens. Worked out from the link, never stored.
nonisolated enum MeetingApp: Equatable, Sendable {
    case googleMeet, zoom, teams

    var name: String {
        switch self {
        case .googleMeet: "Google Meet"
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        }
    }

    init?(link: URL) {
        guard let scheme = link.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = link.host?.lowercased() else { return nil }
        let path = link.path.lowercased()
        if host == "meet.google.com", path.count > 1 {
            self = .googleMeet
        } else if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoom.com" || host.hasSuffix(".zoom.com"),
                  ["/j/", "/my/", "/w/", "/s/"].contains(where: { path.hasPrefix($0) }) {
            self = .zoom
        } else if host == "teams.microsoft.com" || host == "teams.live.com",
                  path.contains("meet") {
            self = .teams
        } else {
            return nil
        }
    }
}

/// One calendar event on the Meetings page: it has a call link or other people.
nonisolated struct UpcomingMeeting: Identifiable, Equatable, Sendable {
    let id: String
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let link: URL?
    let attendees: [String]

    var app: MeetingApp? { link.flatMap(MeetingApp.init(link:)) }
    var details: MeetingDetails { MeetingDetails(title: title, calendarEventID: eventID, attendees: attendees) }
}

nonisolated enum CalendarAccess: Equatable, Sendable {
    /// Not asked yet, or only "add events" access (write only): Allow asks for full access.
    case notDetermined
    case allowed
    /// The user said no: Allow opens System Settings, the only place to change it.
    case denied
    /// Blocked by the Mac's own rules (e.g. a managed Mac): nothing the user can switch here.
    case restricted
}

/// Reads the Mac's own calendar (EventKit, read only) for the next 7 days. Google and
/// Outlook calendars already added to the Mac show up with no sign-in. Every EventKit call
/// runs off the main actor: they are IPC round-trips to the calendar daemon.
@MainActor
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    @Published private(set) var access: CalendarAccess = .notDetermined
    @Published private(set) var upcoming: [UpcomingMeeting] = []
    @Published private(set) var isRequesting = false

    nonisolated static let lookahead: TimeInterval = 7 * 86_400

    nonisolated(unsafe) private static let eventStore = EKEventStore()
    private var refreshTask: Task<Void, Never>?
    private var changeObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?

    private init() {}

    /// The next meeting that has not ended and starts within `window`.
    /// The meeting being recorded right now is skipped: it is shown as recording instead.
    func nextMeeting(within window: TimeInterval, now: Date = .now) -> UpcomingMeeting? {
        guard access == .allowed else { return nil }
        return Self.next(in: upcoming, within: window, now: now, excludingEventID: Self.recordingEventID)
    }

    /// Calendar event of the meeting being recorded, if it was started from one.
    static var recordingEventID: String? {
        let recorder = MeetingRecorder.shared
        return recorder.active ? recorder.details?.calendarEventID : nil
    }

    nonisolated static func next(in meetings: [UpcomingMeeting], within window: TimeInterval, now: Date,
                                 excludingEventID: String? = nil) -> UpcomingMeeting? {
        meetings
            .filter { $0.end > now && $0.start <= now.addingTimeInterval(window) }
            .filter { excludingEventID == nil || $0.eventID != excludingEventID }
            .min { $0.start < $1.start }
    }

    /// Reads the calendar only when the user already allowed it. Never shows a prompt.
    func refresh() {
        #if DEBUG
            if DebugSnapshotRenderer.isActive { return }
        #endif
        guard !AppStorageIsolation.isRunningTests else { return }
        observeAppActivation()
        refreshTask?.cancel()
        refreshTask = Task {
            let (status, meetings) = await Task.detached(priority: .utility) { () -> (CalendarAccess, [UpcomingMeeting]) in
                let status = Self.currentAccess()
                guard status == .allowed else { return (status, []) }
                return (status, Self.fetchUpcoming(from: .now))
            }.value
            guard !Task.isCancelled else { return }
            if access != status { access = status }
            if upcoming != meetings { upcoming = meetings }
            if status == .allowed { observeChanges() }
        }
    }

    /// Asks macOS for calendar access. Only called from an "Allow calendar" button.
    /// After a "Don't Allow", macOS will not ask again, so this opens System Settings.
    func requestAccess() {
        guard !AppStorageIsolation.isRunningTests, !isRequesting else { return }
        isRequesting = true
        Task {
            defer { isRequesting = false }
            let status = await Task.detached(priority: .userInitiated) { Self.currentAccess() }.value
            switch status {
            case .allowed:
                break
            case .restricted:
                // A plain message on the page; System Settings can't change it either.
                access = .restricted
                return
            case .denied:
                access = .denied
                PermissionService.shared.openSystemSettings(pane: "Privacy_Calendars")
                return
            case .notDetermined:
                // Also write-only access: macOS asks to upgrade it to full access.
                let granted = await Task.detached(priority: .userInitiated) { await Self.requestFullAccess() }.value
                access = granted ? .allowed : .denied
            }
            refresh()
        }
    }

    /// Coming back from System Settings (or any app) re-reads the access state, so a switch
    /// turned on there shows up without reopening the page.
    private func observeAppActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in CalendarService.shared.refresh() }
        }
    }

    private func observeChanges() {
        guard changeObserver == nil else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in CalendarService.shared.refresh() }
        }
    }

    #if DEBUG
        /// Snapshot renderer only: show this calendar state without touching EventKit.
        func showPreview(access: CalendarAccess, upcoming: [UpcomingMeeting]) {
            guard DebugSnapshotRenderer.isActive else { return }
            self.access = access
            self.upcoming = upcoming
        }
    #endif

    // MARK: - EventKit (off the main actor)

    nonisolated private static func currentAccess() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: .allowed
        case .notDetermined, .writeOnly: .notDetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    nonisolated private static func requestFullAccess() async -> Bool {
        (try? await eventStore.requestFullAccessToEvents()) ?? false
    }

    nonisolated private static func fetchUpcoming(from now: Date) -> [UpcomingMeeting] {
        let store = eventStore
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-3 * 3_600), end: now.addingTimeInterval(lookahead), calendars: nil)
        return store.events(matching: predicate)
            .compactMap(meeting(from:))
            .filter { $0.end > now }
            .sorted { $0.start < $1.start }
    }

    nonisolated private static func meeting(from event: EKEvent) -> UpcomingMeeting? {
        guard !event.isAllDay, event.status != .canceled,
              let start = event.startDate, let end = event.endDate else { return nil }
        let participants = event.attendees ?? []
        if participants.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) { return nil }
        let others = participants.filter { !$0.isCurrentUser }.map { displayName(name: $0.name, url: $0.url) }
        let link = meetingLink(in: [event.url?.absoluteString, event.location, event.notes])
        guard isMeeting(link: link, otherAttendees: others.count) else { return nil }
        let eventID = event.eventIdentifier ?? event.calendarItemIdentifier
        let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return UpcomingMeeting(
            id: "\(eventID)|\(Int(start.timeIntervalSince1970))", eventID: eventID,
            title: title.isEmpty ? "Meeting" : title, start: start, end: end, link: link, attendees: others)
    }

    // MARK: - Pure helpers (tested)

    /// An event counts as a meeting when it has a call link or anyone else is invited.
    nonisolated static func isMeeting(link: URL?, otherAttendees: Int) -> Bool {
        link != nil || otherAttendees > 0
    }

    /// The first Google Meet, Zoom or Teams link in the event's URL, location or notes.
    nonisolated static func meetingLink(in texts: [String?]) -> URL? {
        for text in texts.compactMap({ $0 }) where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            for match in linkPattern.matches(in: text, range: range) {
                guard let swiftRange = Range(match.range, in: text) else { continue }
                let candidate = text[swiftRange].trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)]>'\""))
                if let url = URL(string: candidate), MeetingApp(link: url) != nil { return url }
            }
        }
        return nil
    }

    nonisolated private static let linkPattern = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"]+"#, options: [.caseInsensitive])

    /// The participant's name, or the address part of `mailto:` when the calendar has no name.
    nonisolated static func displayName(name: String?, url: URL?) -> String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        let raw = url?.absoluteString ?? ""
        let address = raw.lowercased().hasPrefix("mailto:") ? String(raw.dropFirst(7)) : raw
        return address.removingPercentEncoding ?? address
    }
}
