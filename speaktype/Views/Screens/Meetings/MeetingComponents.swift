import AppKit
import KeyboardShortcuts
import SwiftUI

// MARK: - Actions

enum MeetingActions {
    /// Starts recording through the meeting pill (the same route as the meeting shortcut), then
    /// opens the call link. Returns a short notice instead when recording can't start; the
    /// link is then not opened, so the call never starts unrecorded by surprise.
    @discardableResult
    static func joinAndRecord(_ meeting: UpcomingMeeting) -> String? {
        let recorder = MeetingRecorder.shared
        if recorder.active { return "A meeting is already recording." }
        if AudioRecordingService.shared.isMicBusy { return "Stop dictation to record this meeting." }
        // Delivered synchronously: the recorder is active right after if it started.
        NotificationCenter.default.post(name: .meetingToggleRequested, object: meeting.details)
        guard recorder.active else { return "Hum is still finishing a dictation. Try again in a moment." }
        if let link = meeting.link { NSWorkspace.shared.open(link) }
        return nil
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// The meeting shortcut as typed, e.g. "⌃⌥M".
    static var shortcutLabel: String? {
        KeyboardShortcuts.getShortcut(for: .toggleMeeting)?.description
    }
}

// MARK: - Formatting

enum MeetingFormat {
    /// The one time format on Meetings: History's (the Mac's own 12 or 24 hour setting).
    static func time(_ date: Date) -> String { MeetingStore.timeLabel(date) }

    /// "Today", "Tomorrow", "Yesterday", or the date in the Mac's long format.
    static func dayLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) {
            return "Tomorrow"
        }
        if let previous = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: previous) {
            return "Yesterday"
        }
        return MeetingStore.dateLabel(date)
    }

    /// Names when there are one or two people, otherwise "N people". Same on every row.
    static func people(_ attendees: [String]?) -> String? {
        guard let attendees, !attendees.isEmpty else { return nil }
        return attendees.count <= 2 ? attendees.joined(separator: ", ") : "\(attendees.count) people"
    }

    /// "in 25 min", "in 2 h", "now". Nil when it starts tomorrow or later.
    static func startsIn(_ meeting: UpcomingMeeting, now: Date) -> String? {
        if meeting.start <= now { return meeting.end > now ? "now" : nil }
        let minutes = Int((meeting.start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes < 60 { return "in \(minutes) min" }
        guard Calendar.current.isDate(meeting.start, inSameDayAs: now) else { return nil }
        let hours = minutes / 60
        return "in \(hours) h"
    }

    /// Groups items by calendar day: one group per day (unique ids), in first-seen order.
    static func groupedByDay<T>(_ items: [T], date: (T) -> Date, calendar: Calendar = .current) -> [MeetingDay<T>] {
        var groups: [MeetingDay<T>] = []
        var index: [Date: Int] = [:]
        for item in items {
            let day = calendar.startOfDay(for: date(item))
            if let at = index[day] {
                groups[at].items.append(item)
            } else {
                index[day] = groups.count
                groups.append(MeetingDay(day: day, items: [item]))
            }
        }
        return groups
    }
}

struct MeetingDay<T>: Identifiable {
    let day: Date
    var items: [T]
    var id: Date { day }
}

// MARK: - Pill tabs (same look as Statistics' period picker)

struct MeetingTabs<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selection = tab }
                } label: {
                    Text(title(tab))
                        .font(SegmentMetrics.font)
                        .foregroundStyle(selected ? Color.textPrimary : Color.textMuted)
                        .padding(.horizontal, SegmentMetrics.horizontalPadding)
                        .frame(height: SegmentMetrics.height)
                        .background {
                            if selected {
                                Capsule(style: .continuous)
                                    .fill(Color.segmentSelected)
                                    .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.stPlain)
            }
        }
        .padding(SegmentMetrics.trackPadding)
        .background(Capsule(style: .continuous).fill(Color.bgHover))
    }
}

// MARK: - Search field

struct MeetingsSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.app(size: 11))
                .foregroundStyle(Color.textMuted)
            TextField("Search meetings", text: $text)
                .textFieldStyle(.plain)
                .font(Typography.bodySmall)
                .foregroundStyle(Color.textPrimary)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.app(size: 11))
                        .foregroundStyle(Color.textMuted)
                }
                .buttonStyle(.stPlain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 220, height: SegmentMetrics.height + 2 * SegmentMetrics.trackPadding)
        .background(Color.bgHover, in: RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous))
    }
}

// MARK: - Empty and notice states

struct MeetingsNotice<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Color.textPrimary)
            Text(message)
                .font(Typography.bodySmall)
                .foregroundStyle(Color.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions()
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
        .themedCard(padding: 0)
    }
}

extension MeetingsNotice where Actions == EmptyView {
    init(title: String, message: String) {
        self.title = title
        self.message = message
        self.actions = { EmptyView() }
    }
}

// MARK: - Rows

/// Start and end time stacked, as wide as History's date column so titles line up with
/// History's text. 12-hour times ("11:30 AM") shrink to fit.
private struct TimeColumn: View {
    static let width: CGFloat = 40
    let start: String
    let end: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(start)
                .font(Typography.headlineMedium)
                .monospacedDigit()
                .foregroundStyle(Color.textPrimary)
            if let end {
                Text(end)
                    .font(Typography.captionSmall)
                    .monospacedDigit()
                    .foregroundStyle(Color.textMuted)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(width: Self.width, alignment: .leading)
    }
}

/// One calendar meeting: time, title, app and people, and "Join and record".
struct UpcomingMeetingRow: View {
    let meeting: UpcomingMeeting
    var isNext = false
    var now: Date = .now
    @ObservedObject private var recorder = MeetingRecorder.shared
    @State private var notice: String?
    @State private var noticeClear: Task<Void, Never>?

    private var meta: String {
        var parts: [String] = []
        if let app = meeting.app { parts.append(app.name) }
        if let people = MeetingFormat.people(meeting.attendees) { parts.append(people) }
        if let startsIn = MeetingFormat.startsIn(meeting, now: now) { parts.append(startsIn) }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            TimeColumn(start: MeetingFormat.time(meeting.start), end: MeetingFormat.time(meeting.end))
            VStack(alignment: .leading, spacing: 5) {
                Text(meeting.title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                if let notice {
                    // Why recording did not start, in place of the details for a moment.
                    Text(notice)
                        .font(Typography.caption)
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                } else if !meta.isEmpty {
                    Text(meta)
                        .font(Typography.cardMeta)
                        .monospacedDigit()
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            joinButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var joinButton: some View {
        let label = HStack(spacing: 6) {
            Image(systemName: meeting.link == nil ? "record.circle" : "video")
                .font(.app(size: 11))
            Text(meeting.link == nil ? "Record" : "Join and record")
        }
        // Hum's button styles don't dim themselves, so a disabled one is dimmed here.
        if isNext {
            Button(action: join) { label }
                .buttonStyle(.stAction)
                .disabled(recorder.active)
                .opacity(recorder.active ? 0.4 : 1)
        } else {
            Button(action: join) { label }
                .buttonStyle(.stSecondary)
                .disabled(recorder.active)
                .opacity(recorder.active ? 0.4 : 1)
        }
    }

    private func join() {
        guard let message = MeetingActions.joinAndRecord(meeting) else { return }
        notice = message
        noticeClear?.cancel()
        noticeClear = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }
}

/// The meeting being recorded right now, with a running clock and Stop.
struct RecordingNowRow: View {
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(alignment: .center, spacing: 16) {
                TimeColumn(start: MeetingFormat.time(recorder.started ?? context.date), end: nil)

                VStack(alignment: .leading, spacing: 5) {
                    Text(recorder.details?.title ?? "Meeting")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(Color.accentError).frame(width: 6, height: 6)
                        Text(recorder.started == nil ? "Starting…" : "Recording  ·  \(elapsed(at: context.date))")
                            .font(Typography.cardMeta)
                            .monospacedDigit()
                            .foregroundStyle(Color.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    recorder.stop(transcribe: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill").font(.app(size: 10))
                        Text("Stop")
                    }
                }
                .buttonStyle(.stSecondary)
                .disabled(recorder.started == nil)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func elapsed(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(recorder.started ?? date)))
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// A recorded meeting in Past and in a folder. The whole row opens the meeting.
struct PastMeetingRow: View {
    let item: HistoryItem
    let isProcessing: Bool
    let open: () -> Void
    @State private var isHovered = false

    private var meta: String {
        var parts = [item.duration > 0 ? MeetingStore.durationLabel(item.duration) : "Saving"]
        if let people = MeetingFormat.people(item.attendees) { parts.append(people) }
        if let folder = item.folder, !folder.isEmpty { parts.append(folder) }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 16) {
                TimeColumn(
                    start: MeetingFormat.time(item.date),
                    end: item.duration > 0 ? MeetingFormat.time(item.date.addingTimeInterval(item.duration)) : nil)
                VStack(alignment: .leading, spacing: 5) {
                    Text(MeetingStore.displayTitle(item))
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                    Text(meta)
                        .font(Typography.cardMeta)
                        .monospacedDigit()
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MeetingStatusLabel(item: item, isProcessing: isProcessing)

                Image(systemName: "chevron.right")
                    .font(.app(size: 11, weight: .medium))
                    .foregroundStyle(Color.textMuted)
                    .opacity(isHovered ? 1 : 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(isHovered ? Color.bgHover.opacity(0.4) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.stPlain)
        .onHover { isHovered = $0 }
    }
}

/// "Transcribing…", "Waiting to retry", "Transcription failed" or "Partial transcript".
struct MeetingStatusLabel: View {
    let item: HistoryItem
    let isProcessing: Bool

    var body: some View {
        if isProcessing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(item.queuedRetry != nil ? "Waiting to retry" : "Transcribing…")
            }
            .font(Typography.labelSmall)
            .foregroundStyle(Color.textSecondary)
        } else if item.hasPartialMeetingTranscript {
            Text("Partial transcript")
                .font(Typography.labelSmall)
                .foregroundStyle(Color.accentWarning)
        } else if item.isFailed {
            HStack(spacing: 5) {
                Circle().fill(Color.accentError).frame(width: 5, height: 5)
                Text("Transcription failed")
            }
            .font(Typography.labelSmall)
            .foregroundStyle(Color.accentError)
        }
    }
}

/// A day's rows in one box under a mono day label, like Dashboard's sections.
struct MeetingDayGroup<Item: Identifiable, Row: View>: View {
    let label: String
    let items: [Item]
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(label)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider().padding(.horizontal, 16) }
                    row(item)
                }
            }
            .themedCard(padding: 0)
        }
    }
}
