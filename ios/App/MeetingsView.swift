import SwiftUI

struct MeetingsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var recorder: MeetingRecorder
    @EnvironmentObject private var router: AppRouter
    @State private var query = ""
    @State private var confirmDiscard = false

    var body: some View {
        Page(title: "Meetings") {
            recordBox
            let meetings = MeetingSearch.filter(library.meetings.filter { $0.kind == .meeting }, query: query)
            if meetings.isEmpty {
                Box {
                    if query.isEmpty {
                        EmptyState(icon: "person.2", title: "No meetings yet",
                                   message: "Recorded meetings show up here with a transcript and a summary.")
                    } else {
                        EmptyState(icon: "magnifyingglass", title: "No matches", message: "No meeting contains “\(query)”.")
                    }
                }
            } else {
                MeetingList(items: meetings) { router.meetingsPath.append($0) }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search meetings")
        .alert("Discard recording?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard", role: .destructive) { recorder.discard() }
        } message: {
            Text("The recording so far is deleted.")
        }
    }

    @ViewBuilder
    private var recordBox: some View {
        Box {
            if recorder.isActive {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            Circle().fill(recorder.phase == .paused ? Hum.ink3 : Hum.red).frame(width: 10, height: 10)
                            Text(recorder.phase == .paused ? "Paused" : "Recording")
                                .font(.humLabel).foregroundStyle(Hum.ink)
                            Spacer()
                            LevelBars(level: recorder.level, color: Hum.ink, count: 7)
                        }
                        Text(Duration.seconds(recorder.elapsed).hours)
                            .font(.inter(40, 450).monospacedDigit())
                            .foregroundStyle(Hum.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if recorder.phase == .paused {
                            Notice(text: "Paused for a call. Recording picks up when it ends.", tone: .warning)
                            Button("Resume", action: recorder.resumeAfterPause).buttonStyle(.humSecondary)
                        } else {
                            Text("You can lock your phone. Hum keeps listening.")
                                .font(.humSmall).foregroundStyle(Hum.ink2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 8) {
                            Button {
                                if let id = recorder.stop() { router.meetingsPath = [id] }
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                            }
                            .buttonStyle(HumButtonStyle(kind: .primary, fullWidth: true))
                            Button("Discard") { confirmDiscard = true }
                                .buttonStyle(.humSecondary)
                        }
                    }
                    .padding(16)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Record a meeting").font(.humLabel).foregroundStyle(Hum.ink)
                    Text("Put your phone on the table and press record. Hum writes it down and sums it up when you stop.")
                        .font(.humSmall).foregroundStyle(Hum.ink2).fixedSize(horizontal: false, vertical: true)
                    if let error = recorder.error {
                        Text(error).font(.humSmall).foregroundStyle(Hum.red)
                    }
                    Button {
                        Task { await recorder.start() }
                    } label: {
                        Label("Record", systemImage: "record.circle")
                    }
                    .buttonStyle(HumButtonStyle(kind: .primary, fullWidth: true))
                }
                .padding(16)
            }
        }
    }
}

enum MeetingSearch {
    /// Every word must be in the title, transcript, summary or notes; accents ignored.
    static func filter(_ items: [HistoryItem], query: String) -> [HistoryItem] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let haystack = [item.title ?? "", item.transcript, item.summary ?? "", item.notes ?? ""].joined(separator: "\n")
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// Meetings or files grouped by day.
struct MeetingList: View {
    let items: [HistoryItem]
    let open: (UUID) -> Void
    @EnvironmentObject private var library: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Labels.groupedByDay(items), id: \.day) { group in
                Box(title: group.day) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider() }
                        Button { open(item.id) } label: { MeetingRow(item: item) }
                            .buttonStyle(RowPress())
                            .contextMenu {
                                if !item.transcript.isEmpty {
                                    Button("Copy transcript", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.transcript }
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    MeetingProcessor.shared.cancel(item.id)
                                    library.delete(item.id)
                                }
                            }
                    }
                }
            }
        }
    }
}

struct MeetingRow: View {
    let item: HistoryItem
    @EnvironmentObject private var processor: MeetingProcessor

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle).font(.humLabel).foregroundStyle(Hum.ink).lineLimit(1)
                Text(meta).font(.humMeta).foregroundStyle(statusColor).lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.isProcessing == true { ProgressView().controlSize(.small) }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hum.ink3)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    private var meta: String {
        var parts = [Labels.time(item.date)]
        if item.duration > 0 { parts.append(Labels.duration(item.duration)) }
        if item.isProcessing == true {
            if let progress = processor.progress[item.id], progress.total > 1 {
                parts.append("Writing \(progress.done + 1) of \(progress.total)…")
            } else {
                parts.append("Writing…")
            }
        } else if item.isFailed {
            parts.append("Transcription failed")
        } else if item.fromSync == true {
            parts.append("From your Mac")
        }
        return parts.joined(separator: " · ")
    }

    private var statusColor: Color { item.isFailed && item.isProcessing != true ? Hum.red : Hum.ink3 }
}

extension Duration {
    /// 0:07, 12:04, 1:02:09
    var hours: String {
        let seconds = Int(components.seconds)
        if seconds < 3600 { return clock }
        return "\(seconds / 3600):" + String(format: "%02d:%02d", seconds % 3600 / 60, seconds % 60)
    }
}

// MARK: - Detail

struct MeetingDetailView: View {
    enum Section: String, CaseIterable { case summary = "Summary", transcript = "Transcript", notes = "My notes" }

    let id: UUID
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var processor: MeetingProcessor
    @Environment(\.dismiss) private var dismiss
    @State private var section: Section = .summary
    @State private var titleDraft = ""
    @State private var notesDraft = ""
    @State private var confirmDelete = false
    @State private var copied = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if let item = library.item(id) {
                page(item)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let item = library.item(id)
            titleDraft = item?.displayTitle ?? ""
            notesDraft = item?.notes ?? ""
            if item?.summary == nil, item?.transcript.isEmpty == false { section = .transcript }
        }
        .onDisappear(perform: commit)
        .alert("Delete meeting?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                processor.cancel(id)
                library.delete(id)
                dismiss()
            }
        } message: {
            Text("This removes the recording, the transcript, the summary and your notes.")
        }
    }

    private func page(_ item: HistoryItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField(item.kind == .file ? "Audio file" : "Meeting", text: $titleDraft, axis: .vertical)
                        .font(.humTitle)
                        .foregroundStyle(Hum.ink)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .onChange(of: titleFocused) { _, focused in if !focused { commit() } }
                        .onSubmit(commit)
                    Text(Labels.meta(item)).font(.humSmall).foregroundStyle(Hum.ink2)
                }
                statusBlock(item)
                Picker("Section", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                switch section {
                case .summary: summary(item)
                case .transcript: transcript(item)
                case .notes: notes
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Hum.page.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: MeetingExport.markdown(item), subject: Text(item.displayTitle)) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !item.transcript.isEmpty {
                        Button("Copy transcript", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.transcript }
                    }
                    if let summary = item.summary {
                        Button("Copy summary", systemImage: "doc.on.doc") { UIPasteboard.general.string = summary }
                    }
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
    }

    @ViewBuilder
    private func statusBlock(_ item: HistoryItem) -> some View {
        if item.isProcessing == true {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(progressTitle(item)).font(.humLabel).foregroundStyle(Hum.ink)
                    Text("You can leave Hum. It carries on when you come back.")
                        .font(.humMeta).foregroundStyle(Hum.ink2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Hum.box, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if let failure = item.failureReason {
            VStack(alignment: .leading, spacing: 10) {
                Notice(text: (item.hasPartialTranscript ? "Partial transcript. " : "Transcription failed. ") + failure, tone: .error)
                if library.audioURL(item) != nil {
                    Button("Retry transcript") { processor.process(id) }.buttonStyle(.humSecondary)
                } else {
                    Text("Audio file missing").font(.humSmall).foregroundStyle(Hum.ink2)
                }
            }
        }
    }

    private func progressTitle(_ item: HistoryItem) -> String {
        if let progress = processor.progress[item.id], progress.total > 1 {
            return "Transcribing part \(min(progress.done + 1, progress.total)) of \(progress.total)…"
        }
        return "Transcribing…"
    }

    @ViewBuilder
    private func summary(_ item: HistoryItem) -> some View {
        if processor.summarizing.contains(id) {
            HStack(spacing: 8) {
                ProgressView()
                Text("Writing summary…").font(.humBody).foregroundStyle(Hum.ink2)
            }
        } else if let summary = item.summary, !summary.isEmpty {
            MarkdownText(summary)
        } else {
            Box {
                VStack(spacing: 12) {
                    EmptyState(icon: "text.alignleft", title: "No summary yet",
                               message: item.transcript.isEmpty ? "The summary is written once the transcript is ready."
                                                                : "Hum can sum up the decisions, names and to-dos.")
                    if !item.transcript.isEmpty {
                        Button("Write summary") { Task { await processor.summarize(id) } }
                            .buttonStyle(.humPrimary)
                            .padding(.bottom, 16)
                    }
                }
            }
            if let error = processor.summaryErrors[id] {
                Text(error).font(.humSmall).foregroundStyle(Hum.red)
            }
        }
    }

    @ViewBuilder
    private func transcript(_ item: HistoryItem) -> some View {
        let paragraphs = (item.transcript.isEmpty ? (item.partTexts ?? []).joined(separator: "\n") : item.transcript)
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if paragraphs.isEmpty {
            Text(item.isProcessing == true ? "The transcript appears here part by part." : "No transcript.")
                .font(.humBody).foregroundStyle(Hum.ink2)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph).font(.humBody).foregroundStyle(Hum.ink).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = item.transcript
                    copied = true
                }
                .buttonStyle(.humSecondary)
            }
        }
    }

    private var notes: some View {
        ZStack(alignment: .topLeading) {
            if notesDraft.isEmpty {
                Text("Type notes…").font(.humBody).foregroundStyle(Hum.ink3).padding(.top, 8).padding(.leading, 5)
            }
            TextEditor(text: $notesDraft)
                .font(.humBody)
                .foregroundStyle(Hum.ink)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 240)
                // Saved a moment after typing stops, and when leaving the page.
                .task(id: notesDraft) {
                    try? await Task.sleep(for: .milliseconds(800))
                    guard !Task.isCancelled else { return }
                    saveNotes()
                }
        }
        .padding(8)
        .background(Hum.box, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func saveNotes() {
        let notes = notesDraft.isEmpty ? nil : notesDraft
        guard library.item(id)?.notes != notes else { return }
        library.update(id) { $0.notes = notes }
    }

    private func commit() {
        saveNotes()
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = library.item(id), trimmed != item.displayTitle else { return }
        library.update(id) { $0.title = trimmed.isEmpty ? nil : trimmed }
        if trimmed.isEmpty { titleDraft = library.item(id)?.displayTitle ?? "" }
    }
}

/// Renders the summary's light Markdown (headings, bullets, bold) the way the Mac does.
struct MarkdownText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty {
                    Color.clear.frame(height: 2)
                } else if line.hasPrefix("#") {
                    Text(inline(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                        .font(.inter(17, 550)).foregroundStyle(Hum.ink).padding(.top, 6)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").font(.humBody).foregroundStyle(Hum.ink2)
                        Text(inline(String(line.dropFirst(2)))).font(.humBody).foregroundStyle(Hum.ink)
                    }
                } else {
                    Text(inline(line)).font(.humBody).foregroundStyle(Hum.ink)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Bold and italics only. Links are dropped: a summary is model output and must not
    /// carry a tappable address.
    private func inline(_ text: String) -> AttributedString {
        var attributed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in attributed.runs where run.link != nil { attributed[run.range].link = nil }
        return attributed
    }
}

/// The meeting as Markdown, the Mac's export shape.
enum MeetingExport {
    static func markdown(_ item: HistoryItem) -> String {
        var lines = ["# \(item.displayTitle)", "", Labels.meta(item)]
        if let summary = item.summary, !summary.isEmpty { lines += ["", "## Summary", "", summary] }
        if let notes = item.notes, !notes.isEmpty { lines += ["", "## My notes", "", notes] }
        if !item.transcript.isEmpty { lines += ["", "## Transcript", "", item.transcript] }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Files

struct FilesView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var processor: MeetingProcessor
    @EnvironmentObject private var router: AppRouter
    @State private var picking = false

    var body: some View {
        Page(title: "Files") {
            Box {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Transcribe a file").font(.humLabel).foregroundStyle(Hum.ink)
                    Text("Voice memos, call recordings and videos. Hum writes them down and sums them up.")
                        .font(.humSmall).foregroundStyle(Hum.ink2).fixedSize(horizontal: false, vertical: true)
                    if let error = processor.importError {
                        Text(error).font(.humSmall).foregroundStyle(Hum.red)
                    }
                    Button {
                        processor.importError = nil
                        picking = true
                    } label: {
                        Label("Choose a file", systemImage: "folder")
                    }
                    .buttonStyle(HumButtonStyle(kind: .primary, fullWidth: true))
                }
                .padding(16)
            }
            Box(title: "Phone calls") {
                VStack(alignment: .leading, spacing: 10) {
                    Step(number: 1, text: "During a call, tap the record button in the Phone app.")
                    Step(number: 2, text: "Open the recording in Notes and tap Share.")
                    Step(number: 3, text: "Choose Hum. It shows up here, written down.")
                }
                .padding(16)
            }
            let files = library.meetings.filter { $0.kind == .file }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Transcribed").font(.humHeading).foregroundStyle(Hum.ink)
                    MeetingList(items: files) { router.filesPath.append($0) }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: MeetingProcessor.importTypes) { result in
            guard case .success(let url) = result else { return }
            Task {
                if let id = await processor.importFile(url) { router.filesPath.append(id) }
            }
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.mono(12, 500)).foregroundStyle(Hum.ink2)
                .frame(width: 22, height: 22).background(Hum.box, in: Circle())
            Text(text).font(.humSmall).foregroundStyle(Hum.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}
