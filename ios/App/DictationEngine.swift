import AVFoundation
import SwiftUI

/// Keeps the microphone open for a while after Hum is opened, so the keyboard can start and
/// stop dictations without leaving the app you are writing in. Audio is only written to a
/// file between "start" and "stop", and that file is deleted after transcription.
@MainActor
final class DictationEngine: ObservableObject {
    static let shared = DictationEngine()

    /// How long the microphone stays on after the last dictation.
    static let idleWindow: TimeInterval = 30 * 60
    /// One dictation is capped so a forgotten recording never runs for ever.
    static let maxRecording: TimeInterval = 10 * 60
    /// A link from the keyboard counts only if its request is this fresh.
    static let linkWindow: TimeInterval = 20

    @Published private(set) var status = DictationStatus.off
    @Published private(set) var level: Float = 0
    @Published private(set) var lastTranscript: String?
    @Published var micDenied = false

    private let engine = AVAudioEngine()
    private let sink = RecordingSink()
    private var fileURL: URL?
    private var recordingFormat: AVAudioFormat?
    private var heartbeat: Timer?
    private var observer: SignalObserver?
    private var handledRequests: Set<UUID> = []
    private var starting = false
    private var transcription: Task<Void, Never>?
    private var notifications: [NSObjectProtocol] = []

    private init() {
        #if DEBUG
        if SnapshotDirector.isActive { return }
        #endif
        observer = SignalObserver(Bridge.requestName) { [weak self] in self?.handleRequest() }
        let center = NotificationCenter.default
        notifications.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.turnOff(reason: "A call or another app took the microphone.") }
        })
        // Headphones connecting or disconnecting stop the engine and can change its format.
        notifications.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAfterRouteChange() }
        })
        sink.onLevel = { level in
            Task { @MainActor in DictationEngine.shared.level = level }
        }
        // A previous run may have died with the microphone "on"; say so honestly.
        publish(.off)
    }

    var isOn: Bool { engine.isRunning && status.phase != .off }

    // MARK: - Opening from the keyboard

    /// `hum://dictate?request=<id>`: the keyboard had no live microphone, so it wrote a start
    /// request to the shared Keychain and opened Hum. Record only when that request is real and
    /// fresh, so no other app or web page can turn the microphone on through the link.
    func handle(_ url: URL) {
        guard url.scheme == Bridge.urlScheme, url.host == "dictate",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "request" })?.value.flatMap(UUID.init),
              let request = Bridge.read(DictationRequest.self, from: Bridge.requestName),
              request.id == id, request.action == .start,
              abs(Date().timeIntervalSince(request.sent)) < Self.linkWindow else { return }
        Task { await startRecording(id) }
    }

    /// The app's own button.
    func toggleFromApp() {
        switch status.phase {
        case .recording: stopRecording(status.requestID)
        case .transcribing: break
        default: Task { await startRecording(UUID()) }
        }
    }

    func cancelFromApp() {
        if let id = status.requestID { cancelRecording(id) }
    }

    func turnOnWithoutRecording() {
        Task { _ = await ensureMicrophone() }
    }

    // MARK: - Requests from the keyboard

    private func handleRequest() {
        guard let request = Bridge.read(DictationRequest.self, from: Bridge.requestName),
              abs(Date().timeIntervalSince(request.sent)) < 15 else { return }
        switch request.action {
        case .start:
            // With the microphone off, the keyboard opens Hum by link instead.
            guard engine.isRunning else { return }
            Task { await startRecording(request.id) }
        case .stop:
            stopRecording(request.id)
        case .cancel:
            cancelRecording(request.id)
        }
    }

    // MARK: - Microphone

    private func ensureMicrophone() async -> Bool {
        if engine.isRunning { return true }
        guard await AVAudioApplication.requestRecordPermission() else {
            micDenied = true
            return false
        }
        micDenied = false
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            try startEngine()
        } catch {
            turnOff(reason: "Couldn't turn on the microphone.")
            return false
        }
        startHeartbeat()
        if status.phase != .recording, status.phase != .transcribing {
            publish(DictationStatus(phase: .ready, expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
        }
        return true
    }

    private func startEngine() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        let sink = sink
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in sink.receive(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func restartAfterRouteChange() {
        guard status.phase != .off else { return }
        let newFormat = engine.inputNode.outputFormat(forBus: 0)
        // Same format (AirPods switching mode, for example): keep writing to the same file.
        // A different format can't share the file, so finish the recording so far.
        if status.phase == .recording, let recordingFormat,
           recordingFormat.sampleRate != newFormat.sampleRate || recordingFormat.channelCount != newFormat.channelCount {
            stopRecording(status.requestID)
        }
        do {
            try startEngine()
        } catch {
            turnOff(reason: "The microphone changed. Open Hum to turn it on again.")
        }
    }

    // MARK: - Recording

    private func startRecording(_ id: UUID) async {
        guard !starting, status.phase != .recording, status.phase != .transcribing,
              handledRequests.insert(id).inserted else { return }
        starting = true
        defer { starting = false }
        guard !MeetingRecorder.shared.holdsMicrophone else {
            publishFailure("A meeting is recording. Stop it in Hum to dictate.", request: id)
            return
        }
        guard await ensureMicrophone() else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(id.uuidString).m4a")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: 48_000,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            fileURL = url
            recordingFormat = format
            sink.begin(file)
        } catch {
            try? FileManager.default.removeItem(at: url)
            publishFailure("Couldn't start recording.", request: id)
            return
        }
        let now = Date()
        publish(DictationStatus(phase: .recording, requestID: id, startedAt: now,
                                expires: now.addingTimeInterval(Self.maxRecording), heartbeat: now))
    }

    private func stopRecording(_ id: UUID?) {
        guard status.phase == .recording, let id, status.requestID == id, let url = fileURL else { return }
        let failed = sink.end()
        fileURL = nil
        level = 0
        Bridge.writeLevel(0)
        guard !failed else {
            try? FileManager.default.removeItem(at: url)
            publishFailure("Recording failed. Try again.", request: id)
            return
        }
        publish(DictationStatus(phase: .transcribing, requestID: id, startedAt: status.startedAt,
                                expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
        // Finish the upload even if iOS suspends Hum (after a call took the microphone).
        // If time runs out, end the task so iOS suspends Hum instead of killing it; the upload
        // then carries on when Hum runs again.
        let background = BackgroundTask()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Transcription") {
            MainActor.assumeIsolated { background.end() }
        }
        transcription = Task {
            await transcribe(url, request: id)
            background.end()
        }
    }

    private func cancelRecording(_ id: UUID) {
        guard status.requestID == id, status.phase == .recording || status.phase == .transcribing else { return }
        transcription?.cancel()
        discardFile()
        publish(DictationStatus(phase: engine.isRunning ? .ready : .off,
                                expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
    }

    private func discardFile() {
        _ = sink.end()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        level = 0
        Bridge.writeLevel(0)
    }

    private func transcribe(_ url: URL, request id: UUID) async {
        defer { try? FileManager.default.removeItem(at: url) }
        let started = status.startedAt ?? Date()
        let duration = Date().timeIntervalSince(started)
        do {
            let raw = try await TranscriptionRouter.shared.transcribe(url)
            guard !Task.isCancelled, status.requestID == id else { return }
            // "Patty, P-A-T-I" becomes "Pati", with writing polish on or off.
            let dictionary = AppSettings.shared.keywords
            let spelled = await Task.detached { SpelledWords.apply(to: raw, dictionary: dictionary) }.value
            let text = await TextModel.polish(spelled)
            guard !Task.isCancelled, status.requestID == id else { return }
            lastTranscript = text
            Library.shared.add(HistoryItem(id: id, date: started, kind: .dictation, transcript: text, duration: duration))
            publish(DictationStatus(phase: .finished, requestID: id, text: text,
                                    expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
            HumSync.shared.dictationAdded()
        } catch {
            guard !Task.isCancelled, status.requestID == id else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "Transcription failed. Try again."
            publishFailure(message, request: id)
        }
    }

    // MARK: - Status

    /// Turns the microphone off. A dictation in progress is still written down: the
    /// recording so far is transcribed and a running transcription finishes.
    func turnOff(reason: String? = nil) {
        let wasRecording = status.phase == .recording
        if wasRecording { stopRecording(status.requestID) }
        if status.phase == .recording { discardFile() }
        heartbeat?.invalidate()
        heartbeat = nil
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        // Keep a dictation that is still being written down, or the reason it failed.
        guard status.phase != .transcribing, !(wasRecording && status.phase == .failed) else { return }
        var off = DictationStatus.off
        off.error = reason
        publish(off)
    }

    private func publishFailure(_ message: String, request: UUID?) {
        publish(DictationStatus(phase: .failed, requestID: request, error: message,
                                expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
    }

    private func publish(_ new: DictationStatus) {
        status = new
        try? Bridge.send(new, to: Bridge.statusName)
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.status.phase != .off else { return }
                if self.status.expires <= Date() {
                    if self.status.phase == .recording { self.stopRecording(self.status.requestID) } else { self.turnOff() }
                    return
                }
                var beat = self.status
                beat.heartbeat = Date()
                // Quiet write: the keyboard reads the heartbeat when it looks, no notification.
                self.status = beat
                Bridge.write(beat, to: Bridge.statusName)
            }
        }
    }
}

/// One background-time grant, ended exactly once (by the upload or by iOS's deadline).
@MainActor
final class BackgroundTask {
    var id: UIBackgroundTaskIdentifier = .invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Writes microphone buffers to the open file on the audio thread and reports the level.
/// Only the lock-protected file crosses threads; buffers never leave the tap callback.
final class RecordingSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var failed = false
    private var lastLevel = Date.distantPast
    var onLevel: (@Sendable (Float) -> Void)?

    func begin(_ file: AVAudioFile) {
        lock.withLock {
            self.file = file
            failed = false
        }
    }

    /// Closes the file. Returns true when a write failed along the way.
    func end() -> Bool {
        lock.withLock {
            file = nil
            return failed
        }
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        let recording: Bool = lock.withLock {
            guard let file else { return false }
            do { try file.write(from: buffer) } catch { failed = true }
            return true
        }
        guard recording, Date().timeIntervalSince(lastLevel) > 0.1 else { return }
        lastLevel = Date()
        let level = Self.level(buffer)
        Bridge.writeLevel(level)
        onLevel?(level)
    }

    private static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        // Speech sits around -40...-10 dBFS; map that to 0...1.
        let db = 20 * log10(max(rms, 0.000_01))
        return min(1, max(0, (db + 50) / 40))
    }
}

#if DEBUG
extension DictationEngine {
    /// Screenshots only: shows a state without touching the microphone or the keyboard.
    func setPreview(_ status: DictationStatus, transcript: String?) {
        self.status = status
        lastTranscript = transcript
        level = status.phase == .recording ? 0.5 : 0
    }
}
#endif
