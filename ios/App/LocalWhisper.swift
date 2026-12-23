import Foundation
#if canImport(WhisperKit)
import WhisperKit
#endif

/// Whisper models that run on this iPhone, the same files the Mac uses (WhisperKit).
struct LocalModel: Identifiable, Equatable {
    let id: String
    let name: String
    let note: String
    let sizeLabel: String
}

enum LocalModels {
    static let all: [LocalModel] = [
        LocalModel(id: "openai_whisper-large-v3-v20240930_turbo_632MB", name: "Whisper Large v3 Turbo",
                   note: "Best for Swedish and English", sizeLabel: "632 MB"),
        LocalModel(id: "openai_whisper-small", name: "Whisper Small",
                   note: "Faster, less accurate", sizeLabel: "486 MB"),
        LocalModel(id: "openai_whisper-base", name: "Whisper Base",
                   note: "Fastest, for short notes", sizeLabel: "146 MB"),
    ]

    static var recommended: LocalModel { all[0] }
    static func model(_ id: String) -> LocalModel? { all.first { $0.id == id } }
}

/// Downloads, keeps and runs the on-device models. Only one model is loaded at a time.
@MainActor
final class LocalWhisper: ObservableObject {
    static let shared = LocalWhisper()

    /// 0...1 per model while it downloads.
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var downloaded: Set<String> = []
    @Published private(set) var failures: [String: String] = [:]

    private var tasks: [String: Task<Void, Never>] = [:]
    #if canImport(WhisperKit)
    private var pipe: WhisperKit?
    #endif
    private var loadedModel: String?

    static var isSupported: Bool {
        #if canImport(WhisperKit)
        return true
        #else
        return false
        #endif
    }

    static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models", isDirectory: true)
    }

    private static let readyFile = ".hum-ready"

    init() {
        if SnapshotMode.active { return }
        downloaded = Set(LocalModels.all.map(\.id).filter { FileManager.default.fileExists(atPath: Self.readyMarker($0).path) })
    }

    private static func folder(_ id: String) -> URL {
        base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(id)", isDirectory: true)
    }

    private static func readyMarker(_ id: String) -> URL { folder(id).appendingPathComponent(readyFile) }

    func isReady(_ id: String) -> Bool { Self.isSupported && downloaded.contains(id) }
    func isDownloading(_ id: String) -> Bool { progress[id] != nil }

    func download(_ id: String) {
        guard Self.isSupported, tasks[id] == nil, !downloaded.contains(id) else { return }
        failures[id] = nil
        progress[id] = 0
        tasks[id] = Task { [weak self] in
            await self?.runDownload(id)
        }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        progress[id] = nil
    }

    func delete(_ id: String) {
        cancel(id)
        downloaded.remove(id)
        if loadedModel == id { unload() }
        let folder = Self.folder(id)
        Task.detached { try? FileManager.default.removeItem(at: folder) }
    }

    private func runDownload(_ id: String) async {
        #if canImport(WhisperKit)
        do {
            try FileManager.default.createDirectory(at: Self.base, withIntermediateDirectories: true)
            let folder = try await WhisperKit.download(variant: id, downloadBase: Self.base) { [weak self] value in
                let fraction = value.fractionCompleted
                Task { @MainActor in
                    guard let self, self.progress[id] != nil else { return }
                    self.progress[id] = min(0.99, fraction)
                }
            }
            try Task.checkCancellation()
            // Loading once fetches the tokenizer and compiles the model for this iPhone, so the
            // first real recording is quick.
            try await load(id, folder: folder)
            FileManager.default.createFile(atPath: folder.appendingPathComponent(Self.readyFile).path, contents: Data())
            downloaded.insert(id)
        } catch is CancellationError {
        } catch {
            failures[id] = "The download stopped. Check your connection and try again."
        }
        #endif
        progress[id] = nil
        tasks[id] = nil
    }

    #if canImport(WhisperKit)
    private func load(_ id: String, folder: URL? = nil) async throws {
        if loadedModel == id, pipe != nil { return }
        unload()
        let config = WhisperKitConfig(model: id, downloadBase: Self.base,
                                      modelFolder: (folder ?? Self.folder(id)).path,
                                      verbose: false, logLevel: .error, prewarm: false, load: true, download: false)
        pipe = try await WhisperKit(config)
        loadedModel = id
    }
    #endif

    func unload() {
        #if canImport(WhisperKit)
        pipe = nil
        #endif
        loadedModel = nil
    }

    func transcribe(_ file: URL, model id: String, languages: [String], keywords: [String]) async throws -> String {
        #if canImport(WhisperKit)
        guard downloaded.contains(id) else { throw TranscriptionError.localModelMissing }
        do {
            try await load(id)
        } catch {
            throw TranscriptionError.localFailed
        }
        guard let pipe else { throw TranscriptionError.localFailed }
        var options = DecodingOptions()
        options.task = .transcribe
        options.language = languages.count == 1 ? languages[0] : nil
        // No single language: let Whisper detect it, or it writes English.
        options.detectLanguage = options.language == nil
        options.chunkingStrategy = .vad
        let results: [TranscriptionResult]
        do {
            results = try await pipe.transcribe(audioPath: file.path, decodeOptions: options)
        } catch {
            throw TranscriptionError.localFailed
        }
        let text = Self.clean(results.map(\.text).joined(separator: " "))
        guard !text.isEmpty else { throw TranscriptionError.empty }
        return text
        #else
        throw TranscriptionError.localModelMissing
        #endif
    }

    /// Drops Whisper's markers ("[BLANK_AUDIO]", "(music)", "<|en|>") and extra spaces.
    static func clean(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"<\|[^|]*\|>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#if DEBUG
extension LocalWhisper {
    func setPreview(downloaded: Set<String>, progress: [String: Double]) {
        self.downloaded = downloaded
        self.progress = progress
        failures = [:]
    }
}
#endif
