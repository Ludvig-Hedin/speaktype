import AVFoundation
import UIKit
import UniformTypeIdentifiers

/// Writes meetings and imported files down in ten-minute parts, saving after each part, so
/// a failure or a closed app only costs the part in progress. Then writes the summary.
@MainActor
final class MeetingProcessor: ObservableObject {
    static let shared = MeetingProcessor()

    /// Parts done / parts in total, for the progress line.
    @Published private(set) var progress: [UUID: (done: Int, total: Int)] = [:]
    @Published private(set) var summarizing: Set<UUID> = []
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Items stopped because background time ran out; they continue once Hum is in front.
    private var expired: Set<UUID> = []

    private var library: Library { .shared }

    func isRunning(_ id: UUID) -> Bool { running[id] != nil }

    /// Starts (or continues) writing the item down.
    func process(_ id: UUID) {
        guard running[id] == nil, let item = library.item(id), library.audioURL(item) != nil else { return }
        library.update(id, touch: false) {
            $0.isProcessing = true
            $0.failureReason = nil
        }
        let background = BackgroundTask()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Meeting transcript") { [weak self] in
            // Out of background time: stop here. What is done is saved; it continues when Hum opens.
            MainActor.assumeIsolated {
                if self?.running[id] != nil { self?.expired.insert(id) }
                self?.running[id]?.cancel()
                background.end()
            }
        }
        running[id] = Task { [weak self] in
            await self?.run(id)
            background.end()
        }
    }

    /// Continues everything that was stopped by a closed app or lost background time.
    func resumeAll() {
        for id in library.takeInterrupted() { process(id) }
        for item in library.meetings where item.isProcessing == true && running[item.id] == nil { process(item.id) }
    }

    func cancel(_ id: UUID) {
        running[id]?.cancel()
        running[id] = nil
        progress[id] = nil
        library.update(id, touch: false) { $0.isProcessing = false }
    }

    private func run(_ id: UUID) async {
        defer {
            running[id] = nil
            progress[id] = nil
            // Hum came back while the stopped task was still winding down: carry on now.
            if expired.remove(id) != nil, UIApplication.shared.applicationState == .active,
               library.item(id)?.isProcessing == true {
                process(id)
            }
        }
        guard let item = library.item(id), let audio = library.audioURL(item) else { return }
        do {
            let asset = AVURLAsset(url: audio)
            let duration: Double
            do {
                duration = try await asset.load(.duration).seconds
                guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
                    throw ProcessingError.noSound
                }
            } catch let error as ProcessingError {
                throw error
            } catch {
                // A recording cut off by a closed app that could not be read back.
                throw item.duration <= 0 ? ProcessingError.recordingLost : ProcessingError.unreadable
            }
            if item.duration <= 0, duration.isFinite {
                library.update(id, touch: false) { $0.duration = duration }
            }
            let parts = ChunkPlan.parts(duration: duration.isFinite ? duration : item.duration)
            guard !parts.isEmpty else { throw ProcessingError.noSound }
            var texts = item.partCount == parts.count ? (item.partTexts ?? []) : []
            library.update(id, touch: false) { $0.partCount = parts.count }
            progress[id] = (texts.count, parts.count)
            for index in texts.count..<parts.count {
                try Task.checkCancellation()
                let text = try await transcribePart(asset: asset, source: audio, part: parts[index], single: parts.count == 1)
                texts.append(text)
                library.update(id, touch: false) { $0.partTexts = texts }
                progress[id] = (texts.count, parts.count)
            }
            let transcript = ChunkPlan.join(texts)
            guard !transcript.isEmpty else { throw TranscriptionError.empty }
            library.update(id) {
                $0.transcript = transcript
                $0.partTexts = nil
                $0.isProcessing = false
                $0.failureReason = nil
            }
            if AppSettings.shared.summarizeMeetings, TextModel.canSummarize {
                await summarize(id)
            }
        } catch is CancellationError {
            // Stays "processing" so it continues when Hum is open again.
        } catch {
            guard !Task.isCancelled else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "Transcription failed. Try again."
            library.update(id, touch: false) {
                $0.isProcessing = false
                $0.failureReason = message
            }
        }
    }

    /// One part as its own small m4a. A single short m4a is sent as it is.
    private func transcribePart(asset: AVURLAsset, source: URL, part: ChunkPlan.Part, single: Bool) async throws -> String {
        if single, source.pathExtension.lowercased() == "m4a" {
            return try await transcribeWithRetry(source)
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("part-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: out) }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ProcessingError.unreadable
        }
        export.timeRange = CMTimeRange(start: CMTime(seconds: part.start, preferredTimescale: 600),
                                       duration: CMTime(seconds: part.length, preferredTimescale: 600))
        do {
            try await export.export(to: out, as: .m4a)
        } catch {
            throw ProcessingError.unreadable
        }
        return try await transcribeWithRetry(out)
    }

    /// The router already retries quick failures; one more try after a pause covers a dropped
    /// connection on a long meeting. Silence in one part is fine.
    private func transcribeWithRetry(_ file: URL) async throws -> String {
        do {
            return try await TranscriptionRouter.shared.transcribe(file)
        } catch TranscriptionError.empty {
            return ""
        } catch let error as TranscriptionError where error.isTemporary {
            try await Task.sleep(for: .seconds(5))
            do {
                return try await TranscriptionRouter.shared.transcribe(file)
            } catch TranscriptionError.empty {
                return ""
            }
        }
    }

    func summarize(_ id: UUID) async {
        guard let item = library.item(id), !item.transcript.isEmpty, !summarizing.contains(id) else { return }
        summarizing.insert(id)
        summaryErrors[id] = nil
        defer { summarizing.remove(id) }
        do {
            let summary = try await TextModel.summarize(item.transcript)
            library.update(id) { $0.summary = summary }
        } catch {
            summaryErrors[id] = (error as? LocalizedError)?.errorDescription ?? "Couldn't write the summary. Try again."
        }
    }

    @Published var summaryErrors: [UUID: String] = [:]

    // MARK: - Files

    /// Copies an audio or video file into Hum and writes it down. Returns the new item's id.
    @discardableResult
    func importFile(_ url: URL, title: String? = nil) async -> UUID? {
        let id = UUID()
        let folder = library.folderURL(id)
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let name = "source.\(ext)"
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(name)
            try await Task.detached {
                var error: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readable in
                    do { try FileManager.default.copyItem(at: readable, to: target) } catch { copyError = error }
                }
                if let error { throw error }
                if let copyError { throw copyError }
            }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            importError = "Hum couldn't open that file."
            return nil
        }
        let asset = AVURLAsset(url: folder.appendingPathComponent(name))
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let fallback = url.deletingPathExtension().lastPathComponent
        let item = HistoryItem(id: id, date: created > Date() ? Date() : created, kind: .file,
                               duration: duration.isFinite ? duration : 0,
                               title: title ?? Self.niceTitle(fallback), audioFileName: name)
        library.add(item)
        process(id)
        return id
    }

    @Published var importError: String?

    /// "Recording 2026-12-13 at 10.42.11" stays; "abc_123-final" becomes "abc 123 final".
    static func niceTitle(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Audio file" : String(cleaned.prefix(80))
    }

    static let importTypes: [UTType] = [.audio, .movie, .mpeg4Audio, .mp3, .wav, .aiff]
}

enum ProcessingError: LocalizedError {
    case noSound, unreadable, recordingLost

    var errorDescription: String? {
        switch self {
        case .noSound: return "This file has no sound to write down."
        case .unreadable: return "Hum couldn't read this audio."
        case .recordingLost: return "Hum was closed during the recording, and the audio couldn't be saved."
        }
    }
}

#if DEBUG
extension MeetingProcessor {
    func setPreview(_ id: UUID?, done: Int, total: Int) {
        progress = [:]
        if let id { progress[id] = (done, total) }
    }
}
#endif
