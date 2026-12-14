import AVFoundation
import SwiftUI

@main
struct HumKeyboardSpike: App {
    @StateObject private var recorder = Recorder()

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("Hum keyboard spike").font(.title2.bold())
                Text("Arming turns on the microphone for up to 45 seconds. Switch to a text field in another app and use Hum Spike Keyboard to start and stop one test dictation.")
                Text("The audio is discarded. The keyboard inserts a fixed sentence.")
                    .foregroundStyle(.secondary)
                Text(recorder.message)
                    .accessibilityIdentifier("recorder-status")
                Button(recorder.armed ? "Stop microphone" : "Arm microphone") {
                    Task { await recorder.toggle() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(recorder.requestingPermission)
                Spacer()
            }
            .padding(24)
        }
    }
}

@MainActor
final class Recorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var message = "Microphone off"
    @Published private(set) var armed = false
    @Published private(set) var requestingPermission = false

    private var recorder: AVAudioRecorder?
    private var status: Status?
    private var startedAt: TimeInterval?
    private var deadline: Timer?
    private var observer: SignalObserver?
    private var interruption: NSObjectProtocol?

    override init() {
        super.init()
        observer = SignalObserver(Bridge.request) { [weak self] in self?.handleRequest() }
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ==
                    AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.end("Microphone interrupted") }
        }
    }

    func toggle() async {
        if armed {
            end("Microphone off")
            return
        }
        requestingPermission = true
        defer { requestingPermission = false }
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Allow microphone access in Settings."
            return
        }

        let id = UUID()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hum-keyboard-spike.m4a")
        let session = AVAudioSession.sharedInstance()
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers])
            try session.setActive(true)
            let input = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1
            ])
            recorder = input
            input.delegate = self
            guard input.record(forDuration: 45) else { throw CocoaError(.fileWriteUnknown) }
            let ready = Status(armID: id, phase: .ready, expires: Date().addingTimeInterval(45))
            try Bridge.send(ready, to: Bridge.status)
            status = ready
            armed = true
            message = "Microphone on. Switch to the keyboard."
            deadline = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.end("Session expired. Microphone off.") }
            }
        } catch {
            if recorder == nil { try? session.setActive(false) }
            end("Could not arm microphone: \(error.localizedDescription)")
        }
    }

    private func handleRequest() {
        guard let status, let recorder, armed, recorder.isRecording, status.expires > Date(),
              let request = Bridge.read(Request.self, from: Bridge.request),
              request.armID == status.armID else { return }

        switch (request.action, status.phase) {
        case (.start, .ready):
            startedAt = recorder.currentTime
            let active = Status(armID: status.armID, phase: .recording, expires: status.expires,
                                requestID: request.id)
            do {
                try Bridge.send(active, to: Bridge.status)
                self.status = active
                message = "Dictating. Microphone on."
            } catch {
                end("Could not acknowledge dictation.")
            }
        case (.stop, .recording) where request.id == status.requestID:
            guard let startedAt else { return }
            let duration = recorder.currentTime - startedAt
            let result = Status(armID: status.armID, phase: .finished, expires: status.expires,
                                requestID: request.id, text: "This is a test dictation from Hum.")
            end("Microphone off. Test dictation lasted \(max(0, duration).formatted(.number.precision(.fractionLength(1)))) s.",
                result: result)
        case (.stop, .ready):
            end("Dictation cancelled. Microphone off.")
        default:
            break
        }
    }

    private func end(_ message: String, result: Status? = nil) {
        deadline?.invalidate()
        deadline = nil
        if let recorder {
            self.recorder = nil
            recorder.delegate = nil
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            try? AVAudioSession.sharedInstance().setActive(false)
        }
        defer {
            status = nil
            startedAt = nil
            armed = false
        }
        self.message = message
        if let status {
            let final = result ?? Status(armID: status.armID, phase: .ended, expires: status.expires)
            do {
                try Bridge.send(final, to: Bridge.status)
            } catch {
                self.message = "Microphone off. Could not send result."
            }
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let recorderID = ObjectIdentifier(recorder)
        Task { @MainActor in
            guard self.recorder.map(ObjectIdentifier.init) == recorderID else { return }
            end(flag ? "Session expired. Microphone off." : "Recording ended early. Microphone off.")
        }
    }
}
