import AVFoundation
import SwiftUI

/// Keeps the microphone open for a while after Hum is opened, so the keyboard can start and
/// stop dictations without leaving the app you are writing in. Audio is only written to a
/// file between "start" and "stop", and that file is deleted after transcription.
@MainActor
final class DictationEngine: ObservableObject {
    static let shared = DictationEngine()

    /// How long the microphone stays on after the last dictation.
    static let idleWindow: TimeInterval = 5 * 60
    /// One dictation is capped so a forgotten recording never runs for ever.
    static let maxRecording: TimeInterval = 10 * 60

    @Published private(set) var status = DictationStatus.off
    @Published private(set) var level: Float = 0
    @Published private(set) var lastTranscript: String?
    @Published var micDenied = false

    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var heartbeat: Timer?
    private var observer: SignalObserver?
    private var handledRequests: Set<UUID> = []
    private var transcription: Task<Void, Never>?
    private var lastLevelWrite = Date.distantPast
    private var interruption: NSObjectProtocol?

    private init() {
        observer = SignalObserver(Bridge.requestName) { [weak self] in self?.handleRequest() }
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.turnOff(reason: "A call or another app took the microphone.") }
        }
        // A previous run may have died with the microphone "on"; say so honestly.
        publish(.off)
    }

    var isOn: Bool { status.phase != .off }

    // MARK: - Opening from the keyboard

    /// `hum://dictate?request=<id>`: the keyboard had no live microphone, so it opened Hum.
    /// Start recording at once, so you can talk while switching back.
    func handle(_ url: URL) {
        guard url.scheme == Bridge.urlScheme, url.host == "dictate" else { return }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "request" }?.value.flatMap(UUID.init) ?? UUID()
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
              Date().timeIntervalSince(request.sent) < 15,
              handledRequests.insert(request.id).inserted || request.action != .start else { return }
        switch request.action {
        case .start:
            guard status.phase == .ready || status.phase == .finished || status.phase == .failed else { return }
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
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                self?.receive(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            turnOff(reason: "Couldn't turn on the microphone.")
            return false
        }
        startHeartbeat()
        publish(DictationStatus(phase: .ready, expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
        return true
    }

    /// Runs on the audio thread.
    nonisolated private func receive(_ buffer: AVAudioPCMBuffer) {
        let level = Self.rms(buffer)
        Task { @MainActor in
            guard let file = self.file else { return }
            do { try file.write(from: buffer) } catch { self.failRecording("Recording failed.") }
            self.level = level
            if Date().timeIntervalSince(self.lastLevelWrite) > 0.1 {
                self.lastLevelWrite = Date()
                Bridge.writeLevel(level)
            }
        }
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        // Speech sits around -40...-10 dBFS; map that to 0...1.
        let db = 20 * log10(max(rms, 0.000_01))
        return min(1, max(0, (db + 50) / 40))
    }

    // MARK: - Recording

    private func startRecording(_ id: UUID) async {
        guard status.phase != .recording, status.phase != .transcribing else { return }
        guard await ensureMicrophone() else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(id.uuidString).m4a")
        do {
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: 48_000,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            fileURL = url
        } catch {
            publishFailure("Couldn't start recording.", request: id)
            return
        }
        handledRequests.insert(id)
        let now = Date()
        publish(DictationStatus(phase: .recording, requestID: id, startedAt: now,
                                expires: now.addingTimeInterval(Self.maxRecording), heartbeat: now))
    }

    private func stopRecording(_ id: UUID?) {
        guard status.phase == .recording, let id, status.requestID == id, let url = fileURL else { return }
        file = nil  // closes the file
        fileURL = nil
        level = 0
        Bridge.writeLevel(0)
        publish(DictationStatus(phase: .transcribing, requestID: id, startedAt: status.startedAt,
                                expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
        transcription = Task { await transcribe(url, request: id) }
    }

    private func cancelRecording(_ id: UUID) {
        guard status.requestID == id, status.phase == .recording || status.phase == .transcribing else { return }
        transcription?.cancel()
        discardFile()
        publishReady()
    }

    private func failRecording(_ message: String) {
        guard status.phase == .recording else { return }
        discardFile()
        publishFailure(message, request: status.requestID)
    }

    private func discardFile() {
        file = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        level = 0
        Bridge.writeLevel(0)
    }

    private func transcribe(_ url: URL, request id: UUID) async {
        defer { try? FileManager.default.removeItem(at: url) }
        guard let key = KeyStore.openRouterKey else {
            publishFailure(Transcriber.Failure.noKey.message, request: id)
            return
        }
        do {
            let text = try await Transcriber(key: key).transcribe(url)
            guard !Task.isCancelled, status.requestID == id else { return }
            lastTranscript = text
            publish(DictationStatus(phase: .finished, requestID: id, text: text,
                                    expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
        } catch let failure as Transcriber.Failure {
            guard !Task.isCancelled else { return }
            publishFailure(failure.message, request: id)
        } catch {
            guard !Task.isCancelled else { return }
            publishFailure(Transcriber.Failure.server(0).message, request: id)
        }
    }

    // MARK: - Status

    func turnOff(reason: String? = nil) {
        transcription?.cancel()
        discardFile()
        heartbeat?.invalidate()
        heartbeat = nil
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        var off = DictationStatus.off
        off.error = reason
        publish(off)
    }

    private func publishReady() {
        publish(DictationStatus(phase: .ready, expires: Date().addingTimeInterval(Self.idleWindow), heartbeat: Date()))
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
                // Quiet writes: the keyboard reads the heartbeat when it looks, no notification.
                self.status = beat
                Bridge.write(beat, to: Bridge.statusName)
            }
        }
    }
}
