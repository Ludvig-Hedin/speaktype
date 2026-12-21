import AVFoundation
import Combine
import CoreMedia
import Foundation

class AudioRecordingService: NSObject, ObservableObject {
    static let shared = AudioRecordingService()  // Shared instance for settings/dashboard sync

    // Chunk publisher: emits the URL of each completed ~4-second audio chunk while recording
    let chunkPublisher = PassthroughSubject<URL, Never>()
    private static let chunkDuration: TimeInterval = 4.0

    @Published var isRecording = false
    @Published var audioLevel: Float = 0.0
    @Published var audioFrequency: Float = 0.0  // Normalized 0...1 representation of pitch
    @Published var availableDevices: [AVCaptureDevice] = []
    @Published var selectedDeviceId: String? {
        didSet {
            // Persist the choice so it survives relaunch — the Settings UI promises the selected
            // device is "used for all recordings", but without this it reset to the first device
            // on every launch.
            if let selectedDeviceId {
                UserDefaults.standard.set(selectedDeviceId, forKey: Self.selectedDeviceKey)
            }
            setupSession()
        }
    }

    var preferredDeviceID: String? {
        selectedDeviceId ?? UserDefaults.standard.string(forKey: Self.selectedDeviceKey)
    }

    private static let selectedDeviceKey = "selectedAudioDeviceId"

    private var captureSession: AVCaptureSession?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var assetWriter: AVAssetWriter?
    private var assetWriterInput: AVAssetWriterInput?
    public private(set) var recordingStartTime: Date?
    private var currentFileURL: URL?
    private var isSessionStarted = false
    private var setupTask: Task<Void, Never>?
    private var isStopping = false  // Flag to prevent appending during stop

    /// Peak normalized level (0...1, −50 dB floor) of the take in progress. audioQueue only.
    private var currentPeakLevel: Float = 0
    /// What the waveform shows, measured against the room (see `VoiceMeter`). audioQueue only.
    private var voiceMeter = VoiceMeter()
    /// Whether any buffer of this take could be measured. Some devices deliver formats the
    /// meter can't read (e.g. non-interleaved multichannel, 24-bit); then we never skip.
    private var didMeasureLevel = false
    /// Below this the take had no voice in it. Measured on real takes 2026-11-23: silent ones
    /// peaked at 0–0.2 (and Whisper turned them into "Thank you."), the quietest speech at 0.36.
    /// Skipped takes stay in History with their audio, so nothing is lost.
    static let speechPeakThreshold: Float = 0.22

    /// Peak level of the last take, or `nil` when it could not be measured.
    /// Read after `stopRecording()` returns.
    func lastRecordingPeakLevel() async -> Float? {
        await withCheckedContinuation { continuation in
            audioQueue.async {
                continuation.resume(returning: self.didMeasureLevel ? self.currentPeakLevel : nil)
            }
        }
    }
    /// True while `startRecording()` is bringing the microphone up (permission, session start,
    /// first buffer). Hotkey toggle logic treats this as "recording" so a second press stops.
    private(set) var isStarting = false

    /// The recorder gave up on a start that is still stuck inside the audio system. Presses
    /// then count as new starts (which report the problem) instead of silent stops.
    private(set) var isStartAbandoned = false

    /// Recording, or about to be. Use for toggle decisions so a press during mic warm-up stops.
    var isRecordingOrStarting: Bool { isRecording || (isStarting && !isStartAbandoned) }

    /// The microphone is in use or still coming up, abandoned starts included. For everything
    /// except the hotkey toggle (meetings, background retries, update checks).
    var isMicBusy: Bool { isRecording || isStarting }

    func abandonStart() {
        guard isStarting else { return }
        isStartAbandoned = true
        invalidateSession()
    }

    // MARK: - audioQueue-confined capture state
    /// Whether sample buffers should be written. Set before `startRunning()` so the very first
    /// delivered buffer is kept, and cleared inside the stop block after the release tail.
    private var captureActive = false
    private var didReceiveFirstBuffer = false
    private var firstBufferWaiter: CheckedContinuation<Void, Never>?
    private var firstBufferGeneration = 0

    /// Extra audio kept after the user lets go, so the last word is not clipped.
    private static let releaseTail: TimeInterval = 0.15
    /// Upper bound on waiting for the microphone to deliver its first buffer.
    private static let firstBufferTimeout: TimeInterval = 0.4

    // MARK: - Chunking state
    private var chunkAssetWriter: AVAssetWriter?
    private var chunkAssetWriterInput: AVAssetWriterInput?
    private var chunkIsSessionStarted = false
    private var chunkStartTime: Date?
    private var chunkFileURL: URL?
    private var isRotatingChunk = false  // Prevents concurrent rotations
    private var shouldDiscardCurrentRecordingOutput = false

    private let audioQueue = DispatchQueue(label: "com.speaktype.audioQueue")

    // MARK: - Capture health (audioQueue only)
    /// Uptime of the capture start, the latest buffer, the latest buffer that was not digital
    /// silence, and the latest buffer loud enough to be speech. The recorder polls these so a
    /// dead microphone is noticed within seconds instead of after a long dictation.
    private var captureStartedAt: TimeInterval = 0
    private var lastBufferAt: TimeInterval?
    private var lastSignalAt: TimeInterval?
    private var lastVoiceAt: TimeInterval?
    /// The capture graph must be rebuilt before the next start: a device came or went, the
    /// session reported an error, or the last take never got audio. A cached session can hold
    /// an input whose hardware is gone and then delivers nothing, take after take.
    private var sessionNeedsRebuild = false
    /// Inputs that have delivered non-zero audio before. Some (noise-suppression virtual mics,
    /// gated USB mics) send exact zeros whenever the room is quiet; on those, zeros are a pause.
    private var devicesWithSignal: Set<String> = []
    private var currentDeviceID: String?

    func captureHealth() async -> CaptureHealth {
        await withCheckedContinuation { continuation in
            audioQueue.async {
                let now = ProcessInfo.processInfo.systemUptime
                let start = self.captureStartedAt
                continuation.resume(returning: CaptureHealth(
                    secondsRecording: now - start,
                    secondsWithoutBuffers: now - (self.lastBufferAt ?? start),
                    secondsWithoutSignal: now - (self.lastSignalAt ?? start),
                    secondsWithoutVoice: now - (self.lastVoiceAt ?? start),
                    heardVoice: self.lastVoiceAt != nil,
                    hadSignal: self.lastSignalAt != nil,
                    deviceSendsZerosWhenQuiet: self.currentDeviceID.map { self.devicesWithSignal.contains($0) } ?? false,
                    isWriting: self.assetWriter?.status == .writing))
            }
        }
    }

    /// Rebuild the capture graph mid-take, for a microphone that has delivered nothing audible
    /// (no buffers, or only exact zeros). The file starts over: it holds no sound yet, and the
    /// new session may deliver a different format than the old writer was set up for.
    /// Refuses once anything audible was recorded, so a repair can never cost spoken audio.
    /// Returns whether the new session is running.
    @discardableResult
    func restartCapture() async -> Bool {
        let deviceId = preferredDeviceID
        return await withCheckedContinuation { continuation in
            audioQueue.async {
                guard self.captureActive, self.lastSignalAt == nil, let url = self.currentFileURL else {
                    continuation.resume(returning: false)
                    return
                }
                AppLogger.warning("Microphone delivered no audio; rebuilding capture", category: AppLogger.audio)
                self.assetWriter?.cancelWriting()
                self.assetWriter = nil
                self.assetWriterInput = nil
                self.isSessionStarted = false
                try? FileManager.default.removeItem(at: url)
                // Keep the URL even if a new writer fails, so stop still ends the take cleanly.
                guard let (writer, input) = try? self.makeWriter(url: url) else {
                    AppLogger.warning("Could not reopen the recording file after a rebuild", category: AppLogger.audio)
                    continuation.resume(returning: false)
                    return
                }
                self.assetWriter = writer
                self.assetWriterInput = input
                self.lastBufferAt = nil
                self.lastSignalAt = nil
                self.lastVoiceAt = nil
                self.configureSession(deviceId: deviceId)
                self.captureSession?.startRunning()
                // Clocks start once the session runs: a slow start is not counted as silence.
                self.captureStartedAt = ProcessInfo.processInfo.systemUptime
                continuation.resume(returning: self.captureSession?.isRunning == true)
            }
        }
    }

    /// Rebuild the capture graph before the next take (e.g. after a start that timed out).
    func invalidateSession() {
        audioQueue.async { self.sessionNeedsRebuild = true }
    }

    private func validatedAudioFileURL(
        at url: URL,
        writer: AVAssetWriter?,
        label: String
    ) -> URL? {
        if let writer {
            switch writer.status {
            case .completed:
                break
            case .failed:
                AppLogger.error(
                    "\(label) writer failed",
                    error: writer.error,
                    category: AppLogger.audio
                )
                return nil
            case .cancelled:
                AppLogger.warning("\(label) writer was cancelled", category: AppLogger.audio)
                return nil
            default:
                AppLogger.warning(
                    "\(label) writer finished with status \(String(describing: writer.status.rawValue))",
                    category: AppLogger.audio
                )
                return nil
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            AppLogger.warning("\(label) file missing after finishWriting", category: AppLogger.audio)
            return nil
        }

        do {
            _ = try AVAudioFile(forReading: url)
            return url
        } catch {
            AppLogger.error(
                "\(label) file is unreadable after finishWriting",
                error: error,
                category: AppLogger.audio
            )
            return nil
        }
    }

    /// A writer that failed mid-take leaves a WAV whose header still says "empty", though the
    /// audio before the failure is on disk. Fix the sizes so that speech is kept instead of the
    /// file being deleted. Returns the URL when the repaired file reads as audio.
    nonisolated static func salvageRecording(at url: URL) -> URL? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
              size > 44, size < UInt64(UInt32.max),
              let handle = try? FileHandle(forUpdating: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 64 * 1024), header.count >= 12,
              header.prefix(4) == Data("RIFF".utf8), header[8..<12] == Data("WAVE".utf8) else { return nil }
        func le32(_ at: Int) -> UInt32 {
            header[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        }
        func write32(_ value: UInt32, at offset: UInt64) throws {
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        }
        var position = 12
        while position + 8 <= header.count {
            let id = header[position..<position + 4]
            if id == Data("data".utf8) {
                let dataStart = UInt64(position + 8)
                guard size > dataStart else { return nil }
                do {
                    try write32(UInt32(size - dataStart), at: UInt64(position + 4))
                    try write32(UInt32(size - 8), at: 4)
                    try handle.synchronize()
                } catch { return nil }
                guard (try? AVAudioFile(forReading: url))?.length ?? 0 > 0 else { return nil }
                AppLogger.warning("Recovered audio from a recording whose writer failed", category: AppLogger.audio)
                return url
            }
            let chunkSize = Int(le32(position + 4))
            position += 8 + chunkSize + (chunkSize % 2)
        }
        return nil
    }

    private func resetMainWriterState() {
        assetWriter = nil
        assetWriterInput = nil
        currentFileURL = nil
        isSessionStarted = false
    }

    private func resetChunkWriterState() {
        chunkAssetWriter = nil
        chunkAssetWriterInput = nil
        chunkIsSessionStarted = false
        chunkStartTime = nil
        chunkFileURL = nil
        isRotatingChunk = false
    }

    override init() {
        super.init()
        // `fetchAvailableDevices()` populates `availableDevices` asynchronously on the main queue
        // and restores the persisted (or default) selection once the list is ready, so there is no
        // synchronous device pick here — doing one would race the restore and clobber it.
        fetchAvailableDevices()

        // Old builds wrote 4-second chunk files that nothing reads any more; they pile up
        // (~100 MB on one Mac). Only the full recordings in Recordings/ are kept.
        DispatchQueue.global(qos: .background).async {
            guard let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
            let chunks = support.appendingPathComponent(AppStorageIsolation.supportFolderName).appendingPathComponent("Chunks")
            try? FileManager.default.removeItem(at: chunks)
        }

        // Listen for device changes (plug/unplug)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDeviceChange),
            name: AVCaptureDevice.wasConnectedNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDeviceChange),
            name: AVCaptureDevice.wasDisconnectedNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSessionRuntimeError),
            name: AVCaptureSession.runtimeErrorNotification,
            object: nil
        )
    }

    @objc private func handleDeviceChange(_ notification: Notification) {
        AppLogger.info("Audio device change detected", category: AppLogger.audio)
        audioQueue.async { self.sessionNeedsRebuild = true }
        fetchAvailableDevices()
    }

    @objc private func handleSessionRuntimeError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
        AppLogger.error("Capture session runtime error", error: error, category: AppLogger.audio)
        audioQueue.async { self.sessionNeedsRebuild = true }
    }

    func fetchAvailableDevices() {
        // `AVCaptureDevice.DiscoverySession` construction and `.devices` enumeration touch
        // CoreMedia and can stall the calling thread. This used to run on whatever thread called
        // `init()` (the main thread, as the dashboard window appeared) — a source of the spinning
        // cursor on launch. Do the enumeration on `audioQueue`, then publish on main.
        audioQueue.async { [weak self] in
            let discoverySession = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone],
                mediaType: .audio,
                position: .unspecified
            )
            let devices = discoverySession.devices.filter { device in
                !device.localizedName.localizedCaseInsensitiveContains("Microsoft Teams")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.availableDevices = devices
                // First time we have a device list with nothing chosen yet: restore the user's
                // previously persisted mic if it is still present, otherwise fall back to the first
                // available device. (We never override an existing selection here so we don't fight
                // the user's pick on a manual Refresh.)
                if self.selectedDeviceId == nil {
                    let savedId = UserDefaults.standard.string(forKey: Self.selectedDeviceKey)
                    if let savedId, self.availableDevices.contains(where: { $0.uniqueID == savedId }) {
                        self.selectedDeviceId = savedId
                    } else if let first = self.availableDevices.first {
                        self.selectedDeviceId = first.uniqueID
                    }
                }
            }
        }
    }

    /// Configure the capture graph WITHOUT blocking the caller.
    ///
    /// `AVCaptureSession()` creation and especially `AVCaptureDeviceInput(device:)` are
    /// blocking calls — the first one triggers a CoreMedia/TCC hardware handshake that can
    /// stall the calling thread for a noticeable time. This used to run on the main thread
    /// (via `selectedDeviceId.didSet`, which fires during `init` and from the dashboard),
    /// freezing the UI with a spinning cursor right as a window appeared. Per Apple's
    /// guidance, all session configuration now runs on the serial `audioQueue`, which also
    /// keeps it ordered with start/stop calls.
    func setupSession() {
        let deviceId = selectedDeviceId
        audioQueue.async { [weak self] in
            self?.configureSession(deviceId: deviceId)
        }
    }

    /// Builds the capture graph. MUST be called on `audioQueue`.
    private func configureSession(deviceId: String?) {
        captureSession?.stopRunning()
        sessionNeedsRebuild = false

        let session = AVCaptureSession()

        // Resolve the chosen device; if it can't be found (e.g. the mic was unplugged mid-session),
        // fall back to the system default input. Without this, a stale `selectedDeviceId` leaves
        // `captureSession` nil, so recording produces a silent WAV → "No speech detected" every time
        // until the user manually reselects a device or relaunches.
        let resolvedDevice = deviceId.flatMap { AVCaptureDevice(uniqueID: $0) }
            ?? AVCaptureDevice.default(for: .audio)

        guard let device = resolvedDevice,
            let input = try? AVCaptureDeviceInput(device: device)
        else {
            AppLogger.warning("No audio input device could be opened (requested \(deviceId ?? "nil"))", category: AppLogger.audio)
            captureSession = nil
            audioOutput = nil
            return
        }

        if session.canAddInput(input) {
            session.addInput(input)
        }
        currentDeviceID = device.uniqueID

        let output = AVCaptureAudioDataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: audioQueue)
        }

        audioOutput = output
        captureSession = session

        // Don't start session here - only start when recording begins
        // This prevents continuous CPU usage when idle
    }

    @discardableResult
    func startRecording() async -> Bool {
        guard !MeetingRecorder.shared.active else { MeetingRecorder.shared.dictationRequested(); return false }
        guard !isStarting, !isRecording, !isStopping else { return false }
        isStarting = true
        isStartAbandoned = false
        defer {
            isStarting = false
            isStartAbandoned = false
        }

        let permissionGranted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            permissionGranted = true
        case .notDetermined:
            permissionGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            permissionGranted = false
        }
        guard !Task.isCancelled else { return false }
        guard permissionGranted else { return false }

        // Writer setup and `startRunning()` both block, so they run on `audioQueue`. The writer
        // is ready before the session starts, so the first buffer the mic delivers is recorded.
        let deviceId = selectedDeviceId
        let url: URL? = await withCheckedContinuation { continuation in
            audioQueue.async {
                continuation.resume(returning: self.beginCapture(deviceId: deviceId))
            }
        }
        guard let url else { return false }

        // Replace the old fixed 300ms sleep: report "listening" as soon as audio is flowing.
        await waitForFirstBuffer(timeout: Self.firstBufferTimeout)

        guard !Task.isCancelled else {
            await abortCapture()
            return false
        }

        recordingStartTime = Date()
        isRecording = true
        audioLevel = 0.0
        audioFrequency = 0.0
        print("Recording started: \(url.lastPathComponent)")
        return true
    }

    /// Creates the WAV writer and starts the capture session. MUST be called on `audioQueue`.
    /// Returns the output file URL, or nil when the mic or writer could not start.
    private func beginCapture(deviceId: String?) -> URL? {
        if captureSession == nil || sessionNeedsRebuild {
            configureSession(deviceId: deviceId)
        }
        guard let session = captureSession else { return nil }

        shouldDiscardCurrentRecordingOutput = false
        currentPeakLevel = 0
        voiceMeter = VoiceMeter()
        didMeasureLevel = false
        resetMainWriterState()
        resetChunkWriterState()

        let url = getRecordingsDirectory().appendingPathComponent(
            "recording-\(Date().timeIntervalSince1970).wav")

        do {
            let (writer, writerInput) = try makeWriter(url: url)
            assetWriter = writer
            assetWriterInput = writerInput
            currentFileURL = url
            isSessionStarted = false
        } catch {
            print("Error starting recording: \(error)")
            try? FileManager.default.removeItem(at: url)
            resetMainWriterState()
            return nil
        }

        didReceiveFirstBuffer = false
        lastBufferAt = nil
        lastSignalAt = nil
        lastVoiceAt = nil
        captureActive = true
        if !session.isRunning {
            session.startRunning()
        }
        // Clocks start once the session runs: a slow start is not counted as silence.
        captureStartedAt = ProcessInfo.processInfo.systemUptime

        guard session.isRunning else {
            captureActive = false
            sessionNeedsRebuild = true
            assetWriter?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            resetMainWriterState()
            return nil
        }
        return url
    }

    /// A 16 kHz mono 16-bit WAV writer, already writing. MUST be called on `audioQueue`.
    private func makeWriter(url: URL) throws -> (AVAssetWriter, AVAssetWriterInput) {
        let writer = try AVAssetWriter(outputURL: url, fileType: .wav)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(writerInput) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(writerInput)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return (writer, writerInput)
    }

    /// Suspends until the first sample buffer arrives or `timeout` passes.
    private func waitForFirstBuffer(timeout: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioQueue.async {
                if self.didReceiveFirstBuffer || !self.captureActive {
                    continuation.resume()
                    return
                }
                self.firstBufferGeneration += 1
                let generation = self.firstBufferGeneration
                self.firstBufferWaiter = continuation
                self.audioQueue.asyncAfter(deadline: .now() + timeout) {
                    guard self.firstBufferGeneration == generation,
                        let waiter = self.firstBufferWaiter
                    else { return }
                    self.firstBufferWaiter = nil
                    waiter.resume()
                }
            }
        }
    }

    /// MUST be called on `audioQueue`.
    private func resumeFirstBufferWaiter() {
        guard let waiter = firstBufferWaiter else { return }
        firstBufferWaiter = nil
        waiter.resume()
    }

    /// Tear down a start that was cancelled before it was reported as recording.
    private func abortCapture() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioQueue.async {
                self.captureActive = false
                self.resumeFirstBufferWaiter()
                let writer = self.assetWriter
                let url = self.currentFileURL
                self.resetMainWriterState()
                writer?.cancelWriting()
                if let url { try? FileManager.default.removeItem(at: url) }
                self.captureSession?.stopRunning()
                if self.lastBufferAt == nil { self.sessionNeedsRebuild = true }
                continuation.resume()
            }
        }
    }

    func stopRecording(discardOutput: Bool = false) async -> URL? {
        // Wait for setup to complete if it's running
        _ = await setupTask?.value

        guard !isStopping, isRecording, let url = currentFileURL else { return nil }
        isStopping = true

        if !discardOutput {
            // Ensure minimum recording duration to prevent empty/corrupted WAV files
            if let startTime = recordingStartTime {
                let duration = Date().timeIntervalSince(startTime)
                if duration < 0.5 {
                    try? await Task.sleep(nanoseconds: UInt64((0.5 - duration) * 1_000_000_000))
                }
            }
            // Keep capturing briefly after release so the last word is not cut off.
            try? await Task.sleep(nanoseconds: UInt64(Self.releaseTail * 1_000_000_000))
        }

        isRecording = false
        AppActivity.shared.recordingStopped()
        DispatchQueue.main.async {
            self.audioLevel = 0.0
            self.audioFrequency = 0.0
        }

        return await withCheckedContinuation { continuation in
            audioQueue.async {
                // Stop writing new frames before finalizing.
                self.captureActive = false
                self.resumeFirstBufferWaiter()
                self.shouldDiscardCurrentRecordingOutput = discardOutput

                // --- Finalize the last in-flight chunk ---
                let finishGroup = DispatchGroup()
                var finalizedRecordingURL: URL?
                let discardOutput = self.shouldDiscardCurrentRecordingOutput

                if let lastChunkInput = self.chunkAssetWriterInput,
                    let lastChunkWriter = self.chunkAssetWriter,
                    let lastChunkURL = self.chunkFileURL,
                    self.chunkIsSessionStarted
                {
                    self.resetChunkWriterState()

                    finishGroup.enter()
                    lastChunkInput.markAsFinished()
                    lastChunkWriter.finishWriting {
                        self.audioQueue.async {
                            if discardOutput {
                                try? FileManager.default.removeItem(at: lastChunkURL)
                            } else if let validChunkURL = self.validatedAudioFileURL(
                                at: lastChunkURL,
                                writer: lastChunkWriter,
                                label: "Final chunk"
                            ) {
                                print("🔪 Final chunk saved: \(validChunkURL.lastPathComponent)")
                                self.chunkPublisher.send(validChunkURL)
                            } else {
                                try? FileManager.default.removeItem(at: lastChunkURL)
                            }
                            finishGroup.leave()
                        }
                    }
                }

                // --- Finalize main (full) recording ---
                let writer = self.assetWriter
                let writerInput = self.assetWriterInput
                self.resetMainWriterState()

                if let writer {
                    finishGroup.enter()
                    writerInput?.markAsFinished()
                    writer.finishWriting {
                        self.audioQueue.async {
                            if discardOutput {
                                try? FileManager.default.removeItem(at: url)
                            } else {
                                finalizedRecordingURL = self.validatedAudioFileURL(
                                    at: url,
                                    writer: writer,
                                    label: "Recording"
                                ) ?? Self.salvageRecording(at: url)
                                if let finalizedRecordingURL {
                                    print("Recording finished saving to \(finalizedRecordingURL.path)")
                                } else {
                                    try? FileManager.default.removeItem(at: url)
                                }
                            }
                            finishGroup.leave()
                        }
                    }
                }

                finishGroup.notify(queue: self.audioQueue) {
                    // Keep microphone fully idle outside active recordings.
                    self.captureSession?.stopRunning()
                    if self.lastBufferAt == nil || self.lastSignalAt == nil {
                        AppLogger.warning("Take ended without microphone audio; rebuilding capture next time", category: AppLogger.audio)
                        self.sessionNeedsRebuild = true
                    }
                    self.isStopping = false
                    self.shouldDiscardCurrentRecordingOutput = false
                    continuation.resume(returning: finalizedRecordingURL)
                }
            }
        }
    }

    func requestPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        default:
            print("Microphone access denied")
        }
    }

    private func getRecordingsDirectory() -> URL {
        // Use Application Support instead of Documents for app-managed storage
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]

        let recordingsDir =
            appSupport
            .appendingPathComponent(AppStorageIsolation.supportFolderName)
            .appendingPathComponent("Recordings")

        // Create directory if it doesn't exist
        try? FileManager.default.createDirectory(
            at: recordingsDir,
            withIntermediateDirectories: true
        )

        return recordingsDir
    }

    private func getChunksDirectory() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]

        let chunksDir =
            appSupport
            .appendingPathComponent(AppStorageIsolation.supportFolderName)
            .appendingPathComponent("Chunks")

        try? FileManager.default.createDirectory(
            at: chunksDir,
            withIntermediateDirectories: true
        )

        return chunksDir
    }
}

extension AudioRecordingService: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Only process audio while a capture is active (saves CPU). `captureActive` lives on
        // `audioQueue` (this delegate's queue), so it is set before the session starts and the
        // first delivered buffer is written rather than dropped.
        guard captureActive else { return }
        // Late buffers from a session replaced mid-take must not reach the new writer.
        guard output === audioOutput else { return }

        if !didReceiveFirstBuffer {
            didReceiveFirstBuffer = true
            resumeFirstBufferWaiter()
        }
        let now = ProcessInfo.processInfo.systemUptime
        lastBufferAt = now

        let metering = processAudioLevel(from: sampleBuffer)
        if metering != .measured {
            // Not measured for the silence check: treat flowing buffers as signal so the
            // recorder never warns about, or skips, a microphone it doesn't measure.
            lastSignalAt = now
            lastVoiceAt = now
        }
        if metering == .unreadable {
            // The waveform must still move: use the capture connection's own power meter.
            let power = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
            let level = displayLevel(
                decibels: power, seconds: Float(CMSampleBufferGetDuration(sampleBuffer).seconds))
            DispatchQueue.main.async { self.audioLevel = level }
        }

        guard let writer = assetWriter, let input = assetWriterInput else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // --- Main writer (full recording) ---
        if writer.status == .writing {
            if !isSessionStarted {
                writer.startSession(atSourceTime: pts)
                isSessionStarted = true
            }

            if input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }

        // The full recording is the only persisted output. Chunk streaming has no consumer.
    }

    // MARK: - Chunk Writer Helpers (audioQueue)

    private func appendToChunk(sampleBuffer: CMSampleBuffer, pts: CMTime) {
        guard !isStopping else { return }

        // Initialize first chunk on first buffer
        if chunkAssetWriter == nil {
            startNewChunkWriter(startingAt: pts)
        }

        guard let cw = chunkAssetWriter, let ci = chunkAssetWriterInput,
            cw.status == .writing
        else { return }

        if !chunkIsSessionStarted {
            cw.startSession(atSourceTime: pts)
            chunkIsSessionStarted = true
            chunkStartTime = Date()
        }

        if ci.isReadyForMoreMediaData {
            guard !isStopping else { return }
            ci.append(sampleBuffer)
        }

        // Rotate chunk after chunkDuration seconds
        guard !isRotatingChunk,
            let start = chunkStartTime,
            Date().timeIntervalSince(start) >= Self.chunkDuration
        else { return }

        rotateChunk(nextStartPTS: pts)
    }

    private func startNewChunkWriter(startingAt pts: CMTime) {
        let url = getChunksDirectory().appendingPathComponent(
            "chunk-\(Date().timeIntervalSince1970).wav")
        chunkFileURL = url

        guard let cw = try? AVAssetWriter(outputURL: url, fileType: .wav) else { return }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let ci = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        ci.expectsMediaDataInRealTime = true

        if cw.canAdd(ci) { cw.add(ci) }
        cw.startWriting()

        chunkAssetWriter = cw
        chunkAssetWriterInput = ci
        chunkIsSessionStarted = false
    }

    private func rotateChunk(nextStartPTS: CMTime) {
        isRotatingChunk = true

        guard let oldWriter = chunkAssetWriter,
            let oldInput = chunkAssetWriterInput,
            let finishedURL = chunkFileURL
        else {
            isRotatingChunk = false
            return
        }

        // Detach before finishing so new samples go to the fresh writer
        chunkAssetWriter = nil
        chunkAssetWriterInput = nil
        chunkIsSessionStarted = false
        chunkStartTime = nil
        chunkFileURL = nil

        // Spin up the next chunk immediately so no audio is lost
        startNewChunkWriter(startingAt: nextStartPTS)
        isRotatingChunk = false

        // Finish the old writer asynchronously
        oldInput.markAsFinished()
        oldWriter.finishWriting { [weak self] in
            guard let self = self else { return }
            if self.shouldDiscardCurrentRecordingOutput {
                try? FileManager.default.removeItem(at: finishedURL)
            } else {
                print("🔪 Chunk saved: \(finishedURL.lastPathComponent)")
                self.chunkPublisher.send(finishedURL)
            }
        }
    }

    /// dBFS to the 0...1 level the waveform draws: -50 dB and below is silence (less jittery
    /// than -60), with a small gate so room hiss reads as still.
    nonisolated static func normalizedLevel(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        let clamped = max(-50, min(0, decibels))
        let level = (clamped + 50) / 50
        return level < 0.01 ? 0 : level
    }

    /// The level the waveform draws. Never lower than the fixed scale, so it only adds movement
    /// for voices that scale would call silence. MUST be called on `audioQueue`.
    private func displayLevel(decibels: Float, seconds: Float) -> Float {
        max(Self.normalizedLevel(decibels: decibels), voiceMeter.level(decibels: decibels, seconds: seconds))
    }

    enum Metering: Equatable {
        /// Level shown and counted for this take's silence check.
        case measured
        /// Level shown in the waveform only (multichannel mics, never tuned for the check).
        case displayOnly
        /// Format the meter can't read.
        case unreadable
    }

    /// Updates the live level and, for measured formats, this take's peak.
    func processAudioLevel(from sampleBuffer: CMSampleBuffer) -> Metering {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee
        else { return .unreadable }

        // Multichannel microphones (the MacBook's built-in mic has 3 channels) deliver one buffer
        // per channel. A list sized for one buffer fails silently and the waveform stays flat,
        // so ask how big the list must be first. Channel 0 is enough for a level.
        var sizeNeeded = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &sizeNeeded, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil
        ) == noErr, sizeNeeded >= MemoryLayout<AudioBufferList>.size else { return .unreadable }
        let listMemory = UnsafeMutableRawPointer.allocate(
            byteCount: sizeNeeded, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { listMemory.deallocate() }
        let list = listMemory.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: sizeNeeded,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &blockBuffer
        ) == noErr else { return .unreadable }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let firstBuffer = buffers.first, let data = firstBuffer.mData else { return .unreadable }

        // Non-interleaved: one channel per buffer, so a frame is one sample of this buffer.
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        // The silence threshold was tuned on single-buffer mics; a multichannel mic only drives
        // the waveform, so dictations from it are never skipped as silent.
        let multichannel = nonInterleaved && buffers.count > 1
        let bytesPerFrame = nonInterleaved
            ? Int(asbd.mBitsPerChannel / 8) : Int(asbd.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return .unreadable }

        let frameCount = Int(firstBuffer.mDataByteSize) / bytesPerFrame
        let stride = 4
        let samplesToRead = frameCount / stride

        guard samplesToRead > 0 else { return .unreadable }

        var sumSquares: Float = 0.0
        var zeroCrossings: Int = 0
        var previousSample: Float = 0.0
        // Only formats one of the branches below can read count as a measured level.
        var parsedSamples = false

        if (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 {
            parsedSamples = true
            // Float32 Processing (Standard on Mac)
            let actualData = data.assumingMemoryBound(to: Float.self)
            previousSample = actualData[0]

            for i in 0..<samplesToRead {
                let sample = actualData[i * stride]
                sumSquares += sample * sample

                // Zero Crossing Check
                if (previousSample > 0 && sample <= 0) || (previousSample <= 0 && sample > 0) {
                    zeroCrossings += 1
                }
                previousSample = sample
            }
        } else {
            // Int16 Processing (Fallback)
            if asbd.mBitsPerChannel == 16 {
                parsedSamples = true
                let actualData = data.assumingMemoryBound(to: Int16.self)
                previousSample = Float(actualData[0])

                for i in 0..<samplesToRead {
                    let sample = Float(actualData[i * stride]) / 32768.0
                    sumSquares += sample * sample

                    if (previousSample > 0 && sample <= 0) || (previousSample <= 0 && sample > 0) {
                        zeroCrossings += 1
                    }
                    previousSample = sample
                }
            } else if asbd.mBitsPerChannel == 32 {
                parsedSamples = true
                // Int32 Processing
                let actualData = data.assumingMemoryBound(to: Int32.self)
                previousSample = Float(actualData[0])

                for i in 0..<samplesToRead {
                    let sample = Float(actualData[i * stride]) / 2147483648.0
                    sumSquares += sample * sample

                    if (previousSample > 0 && sample <= 0) || (previousSample <= 0 && sample > 0) {
                        zeroCrossings += 1
                    }
                    previousSample = sample
                }
            }
        }

        guard parsedSamples else { return .unreadable }
        let rms = sqrt(sumSquares / Float(samplesToRead))

        // Convert to Decibels
        // 20 * log10(rms) gives dB.
        let dB = 20 * log10(rms > 0 ? rms : 0.0001)

        let normalizedLevel = Self.normalizedLevel(decibels: dB)
        if normalizedLevel == 0 {
            zeroCrossings = 0
        }

        // Calculate approximate frequency from ZCR
        // Frequency = (Zero Crossings * Sample Rate) / (2 * N)
        // Note: 'stride' reduces effective sample rate for this calculation, so we adjust
        let effectiveSampleRate = Float(asbd.mSampleRate) / Float(stride)
        let _ = (Float(zeroCrossings) * effectiveSampleRate) / (2.0 * Float(samplesToRead))

        // Normalize Frequency for UI (0...1)
        // Human voice fundamental freq is roughly 85Hz - 255Hz, harmonics go higher.
        // Let's map 0-3000Hz (speech range) to 0-1 for visualization
        // But ZCR is noisy, so we just want "more zcr" = "higher pitch"
        // Let's just normalize ZCR relative to the number of samples
        let zcr = Float(zeroCrossings) / Float(samplesToRead)

        // Empirically, ZCR for speech varies. Let's amplify likely speech range.
        var normalizedFreq = zcr * 5.0  // Gain to make changes visible
        normalizedFreq = max(0.0, min(1.0, normalizedFreq))

        // Loudest moment of this take (audioQueue only). Lets the recorder skip clips with no
        // voice at all instead of sending them to a model that invents "Thank you."
        if parsedSamples, rms.isFinite, !multichannel {
            didMeasureLevel = true
            if normalizedLevel > currentPeakLevel { currentPeakLevel = normalizedLevel }
            let now = ProcessInfo.processInfo.systemUptime
            if rms > 0 {
                lastSignalAt = now
                if let currentDeviceID { devicesWithSignal.insert(currentDeviceID) }
            }
            if normalizedLevel >= Self.speechPeakThreshold { lastVoiceAt = now }
        }

        let shownLevel = displayLevel(
            decibels: rms > 0 ? dB : -160, seconds: Float(frameCount) / Float(asbd.mSampleRate))
        DispatchQueue.main.async {
            self.audioLevel = shownLevel
            self.audioFrequency = normalizedFreq
        }
        return multichannel ? .displayOnly : .measured
    }
}
