import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One recorded meeting: title, when, who, and Summary / Transcript / My notes.
struct MeetingDetailView: View {
    enum Tab: String, CaseIterable, Hashable {
        case summary = "Summary"
        case transcript = "Transcript"
        case notes = "My notes"
    }

    let id: UUID
    let onBack: () -> Void

    @ObservedObject private var store = MeetingStore.shared
    @State private var tab: Tab
    @State private var titleDraft: String
    @FocusState private var titleFocused: Bool

    @State private var notes = ""
    @State private var savedNotes = ""
    @State private var notesLoaded = false
    @State private var notesError: String?
    @State private var notesSave: Task<Void, Never>?

    @State private var summary: String?
    @State private var isSummarizing = false
    @State private var summaryError: String?

    @State private var copied = false
    @State private var confirmDelete = false
    @State private var newFolderPrompt = false
    @State private var newFolderName = ""
    @State private var actionError: String?

    init(id: UUID, initialTab: Tab = .summary, onBack: @escaping () -> Void) {
        self.id = id
        self.onBack = onBack
        _tab = State(initialValue: initialTab)
        let item = MeetingStore.shared.meeting(id: id)
        _titleDraft = State(initialValue: item.map(MeetingStore.displayTitle) ?? "")
        _summary = State(initialValue: item?.summary)
        #if DEBUG
            // Snapshots render inside launch where async loads never run: read previews now.
            if DebugSnapshotRenderer.isActive {
                let notes = MeetingStore.shared.previewNotesText(id: id) ?? ""
                _notes = State(initialValue: notes)
                _savedNotes = State(initialValue: notes)
                _notesLoaded = State(initialValue: true)
                _summary = State(initialValue: MeetingStore.shared.previewSummaryText(id: id) ?? item?.summary)
            }
        #endif
    }

    var body: some View {
        Group {
            if let item = store.meeting(id: id) {
                page(item)
            } else {
                Color.clear.onAppear(perform: onBack)
            }
        }
        .task(id: id) { await load() }
        .onDisappear {
            commitTitle()
            flushNotes()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            flushNotesNow()
        }
        .alert("Delete meeting?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                notesSave?.cancel()
                notesSave = nil
                savedNotes = notes
                Task {
                    await store.delete(id: id)
                    onBack()
                }
            }
        } message: {
            Text("This removes the recording, the transcript, the summary and your notes.")
        }
        .alert("New folder", isPresented: $newFolderPrompt) {
            TextField("Folder name", text: $newFolderName)
            Button("Cancel", role: .cancel) { newFolderName = "" }
            Button("Create") {
                let name = newFolderName
                newFolderName = ""
                Task { await store.move(id: id, toFolder: name) }
            }
        } message: {
            Text("The meeting moves into the new folder.")
        }
    }

    private func page(_ item: HistoryItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackRow(title: "Meetings", action: onBack)
                header(item)
                MeetingTabs(tabs: Tab.allCases, selection: $tab) { $0.rawValue }
                switch tab {
                case .summary: summaryTab(item)
                case .transcript: transcriptTab(item)
                case .notes: notesTab
                }
                if let actionError {
                    Text(actionError)
                        .font(Typography.caption)
                        .foregroundStyle(Color.accentError)
                }
            }
            .frame(maxWidth: Constants.UI.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Constants.UI.pageHorizontalPadding)
            .padding(.top, Constants.UI.pageTopPadding)
            .padding(.bottom, Constants.UI.pageTopPadding)
        }
    }

    // MARK: - Header

    private func header(_ item: HistoryItem) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Meeting", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(Typography.displayMedium)
                    .appleTitleTracking()
                    .foregroundStyle(Color.textPrimary)
                    .focused($titleFocused)
                    .onSubmit { commitTitle() }
                    .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                    .help("Rename")
                Text(MeetingStore.metaLine(for: item))
                    .font(Typography.bodySmall)
                    .foregroundStyle(Color.textMuted)
                if let people = item.attendees, !people.isEmpty {
                    Text(people.joined(separator: ", "))
                        .font(Typography.bodySmall)
                        .foregroundStyle(Color.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button { copy(item) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.app(size: 11))
                        Text(copied ? "Copied" : "Copy")
                    }
                }
                .buttonStyle(.stSecondary)
                .disabled(copyText(item).isEmpty)
                // Hum's button styles don't dim themselves. The "…" menu stays usable so Retry
                // and Delete work on a failed meeting.
                .opacity(copyText(item).isEmpty ? 0.4 : 1)
                moreMenu(item)
            }
            .padding(.top, 2)
        }
    }

    private func moreMenu(_ item: HistoryItem) -> some View {
        Menu {
            Button("Copy") { copy(item) }
                .disabled(copyText(item).isEmpty)
            Button("Export Markdown…") { export(item) }
            Button("Retry transcript") {
                Task { await store.history.retryTranscription(id: id) }
            }
            .disabled(!item.isFailed || store.isProcessing(item))
            Menu("Move to folder") {
                ForEach(store.allFolders, id: \.self) { name in
                    Button {
                        Task { await store.move(id: id, toFolder: name) }
                    } label: {
                        if item.folder?.caseInsensitiveCompare(name) == .orderedSame {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
                if !store.allFolders.isEmpty { Divider() }
                Button("New folder…") { newFolderPrompt = true }
                if item.folder != nil {
                    Button("Remove from folder") {
                        Task { await store.move(id: id, toFolder: nil) }
                    }
                }
            }
            Divider()
            Button("Delete…", role: .destructive) { confirmDelete = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 32, height: 30)
                .controlChrome()
                .contentShape(Rectangle())
        }
        .appMenuStyle()
        .fixedSize()
        .accessibilityLabel("More")
    }

    // MARK: - Summary

    @ViewBuilder
    private func summaryTab(_ item: HistoryItem) -> some View {
        if let summary {
            Text(Self.inlineMarkdown(summary))
                .font(Typography.bodyMedium)
                .foregroundStyle(Color.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .themedCard(padding: 0)
        } else if item.transcript.isEmpty {
            MeetingsNotice(
                title: store.isProcessing(item) ? "Transcribing…" : "No transcript yet",
                message: "The summary can be written once the transcript is ready.")
        } else {
            MeetingsNotice(
                title: "No summary yet",
                message: "Hum writes it from the transcript with the model you set in AI Models."
            ) {
                VStack(spacing: 8) {
                    if isSummarizing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Writing summary…")
                                .font(Typography.labelMedium)
                                .foregroundStyle(Color.textSecondary)
                        }
                        .frame(height: 30)
                    } else {
                        Button("Write summary") { writeSummary() }
                            .buttonStyle(.stAction)
                    }
                    if let summaryError {
                        Text(summaryError)
                            .font(Typography.caption)
                            .foregroundStyle(Color.accentError)
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
    }

    private func writeSummary() {
        guard !isSummarizing else { return }
        isSummarizing = true
        summaryError = nil
        Task {
            defer { isSummarizing = false }
            do {
                summary = try await store.writeSummary(id: id)
            } catch RemoteCleanupClient.CleanupError.missingKey {
                summaryError = "Set up a cleanup model in AI Models to write summaries."
            } catch is CancellationError {
                return
            } catch {
                summaryError = "Could not write the summary. \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcriptTab(_ item: HistoryItem) -> some View {
        let processing = store.isProcessing(item)
        if processing && item.transcript.isEmpty {
            MeetingsNotice(
                title: item.queuedRetry != nil ? "Waiting to retry" : "Transcribing…",
                message: "A long meeting can take a few minutes.")
        } else if item.isFailed && !processing && item.transcript.isEmpty {
            failedNotice(item)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if item.isFailed && !processing { failedNotice(item) }
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(MeetingStore.paragraphs(in: item.transcript).enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(Typography.bodyMedium)
                            .foregroundStyle(Color.textPrimary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if processing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("Transcribing the rest…")
                                .font(Typography.caption)
                                .foregroundStyle(Color.textMuted)
                        }
                    }
                }
                .padding(20)
                .themedCard(padding: 0)
            }
        }
    }

    private func failedNotice(_ item: HistoryItem) -> some View {
        MeetingsNotice(
            title: item.hasPartialMeetingTranscript ? "Partial transcript" : "Transcription failed",
            message: item.failureReason ?? "The audio is saved. Try again."
        ) {
            Button("Retry transcript") {
                Task { await store.history.retryTranscription(id: id) }
            }
            .buttonStyle(.stAction)
        }
    }

    // MARK: - Notes

    private var notesTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notesError {
                Text(notesError)
                    .font(Typography.caption)
                    .foregroundStyle(Color.accentError)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                    .scrollContentBackground(.hidden)
                    .lineSpacing(3)
                    .disabled(!notesLoaded)
                    .frame(minHeight: 320)
                if notes.isEmpty, notesError == nil {
                    Text("Type notes…")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textMuted)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(16)
            .themedCard(padding: 0)
        }
        .onChange(of: notes) { _, text in scheduleNotesSave(text) }
    }

    private func scheduleNotesSave(_ text: String) {
        guard notesLoaded, text != savedNotes else { return }
        notesSave?.cancel()
        notesSave = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await saveNotes(text)
        }
    }

    private func saveNotes(_ text: String) async {
        do {
            try await store.saveNotes(text, id: id)
            savedNotes = text
            actionError = nil
        } catch {
            actionError = "Could not save your notes. \(error.localizedDescription)"
        }
    }

    /// Leaving the page queues the save right away (in order) instead of waiting for the pause.
    private func flushNotes() {
        notesSave?.cancel()
        notesSave = nil
        guard notesLoaded, notes != savedNotes else { return }
        store.saveNotesInBackground(notes, id: id)
        savedNotes = notes
    }

    /// Quitting: write before the app exits.
    private func flushNotesNow() {
        notesSave?.cancel()
        notesSave = nil
        guard notesLoaded, notes != savedNotes else { return }
        store.saveNotesNow(notes, id: id)
        savedNotes = notes
    }

    // MARK: - Loading and actions

    private func load() async {
        #if DEBUG
            if DebugSnapshotRenderer.isActive { return }
        #endif
        // Summary first: it is shown on the first tab.
        do {
            let summaryText = try await store.loadSummary(id: id)
            guard !Task.isCancelled else { return }
            // Older summaries (written before meetings had a folder file) live on the item.
            summary = summaryText ?? store.meeting(id: id)?.summary
        } catch {
            guard !Task.isCancelled else { return }
            summary = store.meeting(id: id)?.summary
            // Writing a new summary would fail anyway (saveSummary refuses); say why up front.
            if summary == nil { summaryError = "Your summary file could not be read, so it is left as it is." }
        }
        do {
            let text = try await store.loadNotes(id: id)
            guard !Task.isCancelled else { return }
            notes = text
            savedNotes = text
            notesLoaded = true
            notesError = nil
        } catch {
            // Never save over a notes file that exists but can't be read.
            notesLoaded = false
            notesError = "Your notes file could not be read, so it is left as it is."
        }
    }

    private func commitTitle() {
        guard let item = store.meeting(id: id) else { return }
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != MeetingStore.displayTitle(item) else {
            titleDraft = MeetingStore.displayTitle(item)
            return
        }
        if trimmed.isEmpty { titleDraft = "Meeting" }
        Task { await store.rename(id: id, to: trimmed) }
    }

    /// What Copy takes: the tab on screen.
    private func copyText(_ item: HistoryItem) -> String {
        switch tab {
        case .summary: summary ?? ""
        case .transcript: MeetingStore.paragraphs(in: item.transcript).joined(separator: "\n\n")
        case .notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func copy(_ item: HistoryItem) {
        let text = copyText(item)
        guard !text.isEmpty else { return }
        MeetingActions.copy(text)
        withAnimation { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { copied = false }
        }
    }

    private func export(_ item: HistoryItem) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let safeTitle = MeetingStore.displayTitle(item)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "-")
        panel.nameFieldStringValue = "\(safeTitle).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let markdown = MeetingStore.markdown(for: item, summary: summary, notes: notes)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try markdown.write(to: url, atomically: true, encoding: .utf8)
                }.value
                actionError = nil
            } catch {
                actionError = "Could not export. \(error.localizedDescription)"
            }
        }
    }

    /// Bold, italics and links render; line breaks and list dashes stay as written.
    /// Bold and italics only. Summaries come from an AI reading what people said in the
    /// meeting, so links are stripped: a spoken or injected link must never be one click
    /// away from opening a file, an app or a website.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        // Inline parsing keeps list markers as typed; show them as bullets.
        let bulleted = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop(while: { $0 == " " })
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { return String(line) }
            return String(line.prefix(line.count - trimmed.count)) + "•  " + trimmed.dropFirst(2)
        }.joined(separator: "\n")
        var parsed = (try? AttributedString(
            markdown: bulleted,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in parsed.runs where run.link != nil {
            parsed[run.range].link = nil
        }
        return parsed
    }
}
