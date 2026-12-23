import AVFoundation
import SwiftUI

/// Records a meeting with the phone on the table. Keeps going with the screen off and in other
/// apps (background audio), pauses for phone calls and picks up again after, and stops by
/// itself after three hours. The audio goes straight into the meeting's own folder.
@MainActor
final class MeetingRecorder: NSObject, ObservableObject {
    static let shared = MeetingRecorder()

    enum Phase: Equatable { case idle, recording, paused }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: Float = 0
    @Published private(set) var startedAt: Date?
    @Published var error: String?

    private var recorder: AVAudioRecorder?
    private var starting = false
    private var itemID: UUID?
    private var meter: Timer?
    /// Last time read while recording; after the three-hour limit `currentTime` is back at 0.
    private var lastTime: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    var isActive: Bool { phase != .idle }
    /// Also true while a meeting is starting, so a dictation never takes the microphone then.
    var holdsMicrophone: Bool { phase != .idle || starting }
    var elapsed: TimeInterval { previewElapsed ?? recorder?.currentTime ?? 0 }
    /// Screenshots only.
    var previewElapsed: TimeInterval?

    override init() {
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            MainActor.assumeIsolated { self?.handleInterruption(info) }
        })
    }

    func start() async {
        guard phase == .idle, !starting else { return }
        starting = true
        defer { starting = false }
        error = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Hum needs the microphone. Turn it on in Settings › Hum."
            return
        }
        // The keyboard's microphone hands over to the meeting.
        DictationEngine.shared.turnOff()
        let id = UUID()
        let folder = Library.shared.folderURL(id)
        // Plain 16 kHz audio in a CAF file: what reached the disk stays readable even if iOS
        // closes Hum mid-meeting (an m4a is only readable once it is closed properly).
        let url = folder.appendingPathComponent(Self.audioName)
        let started = Date()
        let session = AVAudioSession.sharedInstance()
        var sessionActivated = false
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            sessionActivated = true
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            var item = HistoryItem(id: id, date: started, kind: .meeting, audioFileName: Self.audioName)
            item.isRecording = true
            guard await Library.shared.addRecording(item) else { throw CocoaError(.fileWriteUnknown) }
            guard recorder.record(forDuration: ChunkPlan.maxMeeting) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
        } catch {
            if sessionActivated { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            Library.shared.discardRecording(id)
            self.error = "Couldn't start recording. Try again."
            return
        }
        itemID = id
        startedAt = started
        phase = .recording
        startMeter()
    }

    /// Stops and hands the meeting to the transcriber. Returns its id.
    @discardableResult
    func stop() -> UUID? {
        guard let recorder, let itemID else { return nil }
        let duration = max(recorder.currentTime, lastTime)
        recorder.stop()
        finish()
        guard duration >= 1 else {
            Library.shared.discardRecording(itemID)
            error = "The recording was too short."
            return nil
        }
        Library.shared.update(itemID, touch: false) {
            $0.isRecording = nil
            $0.duration = duration
        }
        MeetingProcessor.shared.process(itemID)
        return itemID
    }

    func discard() {
        guard let recorder, let itemID else { return }
        recorder.stop()
        finish()
        Library.shared.discardRecording(itemID)
    }

    static let audioName = "audio.caf"

    private func finish() {
        meter?.invalidate()
        meter = nil
        recorder = nil
        itemID = nil
        startedAt = nil
        lastTime = 0
        level = 0
        phase = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startMeter() {
        meter?.invalidate()
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder, recorder.isRecording else { return }
                recorder.updateMeters()
                self.lastTime = recorder.currentTime
                let db = recorder.averagePower(forChannel: 0)
                self.level = min(1, max(0, (db + 50) / 40))
                self.objectWillChange.send()
            }
        }
    }

    private func handleInterruption(_ info: [AnyHashable: Any]?) {
        guard isActive, let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            phase = .paused
            level = 0
        case .ended:
            // Pick up after a call, whatever iOS suggests: the meeting is still going on.
            try? AVAudioSession.sharedInstance().setActive(true)
            if recorder?.record() == true { phase = .recording }
        @unknown default: break
        }
    }

    func resumeAfterPause() {
        guard phase == .paused else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if recorder?.record() == true { phase = .recording }
    }
}

extension MeetingRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        // Reached three hours: save what was recorded.
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.stop()
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.error = "Recording stopped because of an error. What was recorded is saved."
            self.stop()
        }
    }
}

#if DEBUG
extension MeetingRecorder {
    func setPreview(_ phase: Phase, elapsed: TimeInterval) {
        self.phase = phase
        previewElapsed = phase == .idle ? nil : elapsed
        level = phase == .recording ? 0.55 : 0
        startedAt = phase == .idle ? nil : Date().addingTimeInterval(-elapsed)
    }
}
#endif
