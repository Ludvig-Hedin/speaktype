import SwiftUI

/// Meetings: upcoming calendar meetings to join and record, recorded meetings, and folders.
struct MeetingsView: View {
    enum Tab: String, CaseIterable, Hashable {
        case upcoming = "Upcoming"
        case past = "Past"
        case folders = "Folders"
    }

    @ObservedObject private var store = MeetingStore.shared
    @ObservedObject private var calendar = CalendarService.shared
    @ObservedObject private var recorder = MeetingRecorder.shared

    @State private var tab: Tab
    @State private var query = ""
    @State private var openMeetingID: UUID?
    @State private var detailTab: MeetingDetailView.Tab
    @State private var openFolder: String?
    @State private var newFolderName: String?
    @FocusState private var newFolderFocused: Bool

    init(tab: Tab = .upcoming, openMeetingID: UUID? = nil, detailTab: MeetingDetailView.Tab = .summary,
         openFolder: String? = nil) {
        var tab = tab, openMeetingID = openMeetingID, detailTab = detailTab, openFolder = openFolder
        #if DEBUG
            if let preview = MeetingsView.preview {
                tab = preview.tab
                openMeetingID = preview.openMeetingID
                detailTab = preview.detailTab
                openFolder = preview.openFolder
            }
        #endif
        _tab = State(initialValue: tab)
        _openMeetingID = State(initialValue: openMeetingID)
        _detailTab = State(initialValue: detailTab)
        _openFolder = State(initialValue: openFolder)
    }

    var body: some View {
        Group {
            if let id = openMeetingID {
                MeetingDetailView(id: id, initialTab: detailTab) { openMeetingID = nil }
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    page(now: context.date)
                }
            }
        }
        .onAppear { calendar.refresh() }
    }

    // MARK: - Page

    private var folderOpen: String? { tab == .folders ? openFolder : nil }

    /// Same frame as PageScaffold, plus a back link above the title inside a folder.
    private func page(now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // The header stays the same in every tab and inside a folder, so the tabs
                // never move; the folder's back link sits under the tabs instead.
                PageHeader(title: "Meetings", subtitle: subtitle(now: now)) { EmptyView() }
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 12) {
                        MeetingTabs(tabs: Tab.allCases, selection: $tab) { $0.rawValue }
                        Spacer(minLength: 0)
                        MeetingsSearchField(text: $query)
                    }

                    if recorder.active, tab != .folders {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel("Now")
                            RecordingNowRow().themedCard(padding: 0)
                        }
                    }

                    switch tab {
                    case .upcoming: upcoming(now: now)
                    case .past: past
                    case .folders: folders
                    }
                }
            }
            .frame(maxWidth: Constants.UI.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Constants.UI.pageHorizontalPadding)
            .padding(.top, Constants.UI.pageTopPadding)
            .padding(.bottom, Constants.UI.pageTopPadding)
        }
    }

    /// Always one line, so the tabs and search never move between states.
    private func subtitle(now: Date) -> String {
        if let folder = folderOpen {
            let count = MeetingStore.count(in: folder, meetings: store.meetings)
            return "\(folder) · " + (count == 1 ? "1 meeting" : "\(count) meetings")
        }
        if tab == .past {
            let count = store.meetings.count
            if count == 0 { return "No recorded meetings yet" }
            return count == 1 ? "1 recorded meeting" : "\(count) recorded meetings"
        }
        switch calendar.access {
        case .restricted: return "Calendar is turned off on this Mac"
        case .notDetermined, .denied: return "Your calendar isn't connected"
        case .allowed: break
        }
        guard let next = calendar.nextMeeting(within: CalendarService.lookahead, now: now) else {
            return "No meetings in the next 7 days"
        }
        if let startsIn = MeetingFormat.startsIn(next, now: now) {
            return "Next: \(next.title) \(startsIn)"
        }
        return "Next: \(next.title) · \(MeetingFormat.dayLabel(next.start, now: now)) \(MeetingFormat.time(next.start))"
    }

    // MARK: Upcoming

    @ViewBuilder
    private func upcoming(now: Date) -> some View {
        switch calendar.access {
        case .restricted:
            MeetingsNotice(
                title: "Calendar is turned off",
                message: "This Mac's settings don't let apps read the calendar.")
        case .notDetermined, .denied:
            MeetingsNotice(
                title: "See your upcoming meetings",
                message: "Hum reads the calendars on this Mac to show meetings you can join and record."
            ) {
                Button("Allow calendar") { calendar.requestAccess() }
                    .buttonStyle(.stAction)
                    .disabled(calendar.isRequesting)
            }
        case .allowed:
            let meetings = upcomingMeetings(now: now)
            let next = calendar.nextMeeting(within: CalendarService.lookahead, now: now)
            if meetings.isEmpty {
                if query.isEmpty {
                    MeetingsNotice(
                        title: "No meetings in the next 7 days",
                        message: "Meetings with a video link or other people show up here.")
                } else {
                    noMatches
                }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(MeetingFormat.groupedByDay(meetings, date: \.start)) { group in
                        MeetingDayGroup(label: MeetingFormat.dayLabel(group.day, now: now), items: group.items) { meeting in
                            UpcomingMeetingRow(meeting: meeting, isNext: meeting.id == next?.id, now: now)
                        }
                    }
                }
            }
        }
    }

    /// Not yet ended, not the one being recorded (it shows under Now), matching the search.
    private func upcomingMeetings(now: Date) -> [UpcomingMeeting] {
        let recording = CalendarService.recordingEventID
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return calendar.upcoming.filter { meeting in
            guard meeting.end > now, meeting.eventID != recording else { return false }
            let text = ([meeting.title] + meeting.attendees).joined(separator: " ")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    // MARK: Past

    @ViewBuilder
    private var past: some View {
        let all = store.meetings
        let meetings = MeetingStore.search(all, query: query)
        if all.isEmpty {
            MeetingsNotice(title: "No meetings yet", message: recordHint)
        } else if meetings.isEmpty {
            noMatches
        } else {
            pastGroups(meetings)
        }
    }

    private var recordHint: String {
        if let shortcut = MeetingActions.shortcutLabel {
            return "Join one from Upcoming, or press \(shortcut) to record a meeting."
        }
        return "Join one from Upcoming to record it."
    }

    private func pastGroups(_ meetings: [HistoryItem]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(MeetingFormat.groupedByDay(meetings, date: \.date)) { group in
                MeetingDayGroup(label: MeetingFormat.dayLabel(group.day), items: group.items) { item in
                    PastMeetingRow(item: item, isProcessing: store.isProcessing(item)) {
                        openMeetingID = item.id
                    }
                }
            }
        }
    }

    private var noMatches: some View {
        MeetingsNotice(title: "No matches", message: "Nothing matches “\(query)”.")
    }

    // MARK: Folders

    @ViewBuilder
    private var folders: some View {
        if let folder = openFolder {
            VStack(alignment: .leading, spacing: 16) {
                BackRow(title: "Folders") { openFolder = nil }
                folderContents(folder)
            }
        } else {
            folderList
        }
    }

    private var folderList: some View {
        let meetings = store.meetings
        let names = store.allFolders.filter {
            query.isEmpty || $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer(minLength: 0)
                Button {
                    newFolderName = ""
                    newFolderFocused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.app(size: 9, weight: .semibold))
                        Text("New folder")
                    }
                    .font(Typography.labelMedium)
                    .foregroundStyle(Color.textSecondary)
                }
                .buttonStyle(.stPlain)
            }

            if names.isEmpty, newFolderName == nil {
                if query.isEmpty {
                    MeetingsNotice(
                        title: "No folders yet",
                        message: "Make a folder to keep related meetings together.")
                } else {
                    noMatches
                }
            } else {
                VStack(spacing: 0) {
                    if newFolderName != nil {
                        newFolderRow
                        if !names.isEmpty { RowDivider().padding(.horizontal, 16) }
                    }
                    ForEach(Array(names.enumerated()), id: \.element) { index, name in
                        if index > 0 { RowDivider().padding(.horizontal, 16) }
                        FolderRow(name: name, count: MeetingStore.count(in: name, meetings: meetings)) {
                            openFolder = name
                        }
                    }
                }
                .themedCard(padding: 0)
            }
        }
    }

    private var newFolderRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.app(size: 13))
                .foregroundStyle(Color.textMuted)
                .frame(width: 20)
            TextField("Folder name", text: Binding(get: { newFolderName ?? "" }, set: { newFolderName = $0 }))
                .textFieldStyle(.plain)
                .font(Typography.bodyMedium)
                .focused($newFolderFocused)
                .onSubmit(createFolder)
            Button("Cancel") { newFolderName = nil }
                .buttonStyle(.stGhost)
            Button("Add", action: createFolder)
                .buttonStyle(.stSecondary)
                .disabled(MeetingStore.cleanFolderName(newFolderName ?? "").isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func createFolder() {
        guard store.addFolder(newFolderName ?? "") != nil else { return }
        newFolderName = nil
    }

    @ViewBuilder
    private func folderContents(_ folder: String) -> some View {
        let inFolder = store.meetings.filter { $0.folder?.caseInsensitiveCompare(folder) == .orderedSame }
        let meetings = MeetingStore.search(inFolder, query: query)
        if inFolder.isEmpty {
            MeetingsNotice(
                title: "No meetings in this folder",
                message: "Open a meeting and use Move to folder in its menu.")
        } else if meetings.isEmpty {
            noMatches
        } else {
            pastGroups(meetings)
        }
    }

    // MARK: - Snapshot previews

    #if DEBUG
        struct Preview {
            var tab: Tab = .upcoming
            var openMeetingID: UUID?
            var detailTab: MeetingDetailView.Tab = .summary
            var openFolder: String?
        }

        /// Set by the snapshot renderer before it draws the page.
        static var preview: Preview?
    #endif
}

/// "‹ Meetings" style back link.
struct BackRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.app(size: 10, weight: .semibold))
                Text(title)
            }
            .font(Typography.labelMedium)
            .foregroundStyle(Color.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.stPlain)
    }
}

private struct FolderRow: View {
    let name: String
    let count: Int
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.app(size: 13))
                    .foregroundStyle(Color.textMuted)
                    .frame(width: 20)
                Text(name)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(count == 1 ? "1 meeting" : "\(count) meetings")
                    .font(Typography.cardMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.textMuted)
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
