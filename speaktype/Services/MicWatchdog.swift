import AppKit
import Foundation

/// How the microphone is doing in the take in progress (see `AudioRecordingService.captureHealth`).
nonisolated struct CaptureHealth: Equatable, Sendable {
    var secondsRecording: TimeInterval
    /// Seconds since any buffer arrived (or since start, when none has).
    var secondsWithoutBuffers: TimeInterval
    /// Seconds since a buffer that was not pure digital silence.
    var secondsWithoutSignal: TimeInterval
    /// Seconds since a buffer loud enough to be speech.
    var secondsWithoutVoice: TimeInterval
    var heardVoice: Bool
    /// Any buffer that was not exact digital silence. A working microphone always has some
    /// room noise, so this separates a dead input from a quiet room.
    var hadSignal: Bool
    /// This input delivered real audio in an earlier take, so exact zeros mean a quiet room
    /// (some mics gate silence to zero), not a dead input.
    var deviceSendsZerosWhenQuiet: Bool = false
    /// The recording file is still being written.
    var isWriting: Bool = true
}

/// Decides, a few times a second while dictating, whether the microphone is really delivering
/// audio. Born from takes where the pill showed but the mic was dead: the speaker talked for
/// minutes and only learned at the end ("No speech detected").
///
/// First a silent repair (rebuild the capture session), then a clear warning with a sound.
nonisolated struct MicWatchdog {
    enum Action: Equatable {
        case none
        /// Nothing audible recorded yet: rebuild the capture session and start the file over.
        case restart
        /// No speech-level audio, or the input went silent: tell the speaker, keep recording.
        case warnNoVoice
        /// Voice arrived after a warning: back to the normal waveform.
        case recovered
        /// The microphone delivers nothing. With `hadSignal`, keep what was recorded.
        case fail
    }

    /// No buffers at all for this long. Counted from when the session runs, so a Bluetooth
    /// headset that is slow to switch on its microphone has time.
    static let noBuffersRestart: TimeInterval = 2.0
    /// Only exact zeros for this long while buffers flow: input muted or taken. Some headsets
    /// send zeros for a second or two while their link comes up.
    static let zerosRestart: TimeInterval = 3.0
    /// Nothing at speech level since the start: warn (the take keeps recording).
    static let noVoiceWarning: TimeInterval = 6.0
    /// After a rebuild, still no buffers for this long: give up.
    static let deadAfterRestart: TimeInterval = 2.5

    private(set) var restarts = 0
    private(set) var warning = false
    private(set) var failed = false

    mutating func next(_ health: CaptureHealth) -> Action {
        guard !failed else { return .none }
        let noBuffers = health.secondsWithoutBuffers >= Self.noBuffersRestart
        let onlyZeros = health.secondsWithoutSignal >= Self.zerosRestart
            && health.secondsWithoutBuffers < health.secondsWithoutSignal
            && !health.deviceSendsZerosWhenQuiet

        if !health.isWriting, health.secondsRecording >= 0.5 {
            // The file stopped taking audio: anything said from now on would be lost.
            failed = true
            return .fail
        }

        if !health.hadSignal, noBuffers || onlyZeros {
            // Nothing audible yet, so a rebuild costs nothing.
            if restarts == 0 {
                restarts = 1
                return .restart
            }
            if health.secondsWithoutBuffers >= Self.deadAfterRestart || onlyZeros {
                failed = true
                return .fail
            }
            return .none
        }
        if health.hadSignal, noBuffers {
            // The device went away mid-take. Stop and keep what was recorded.
            failed = true
            return .fail
        }
        if warning, health.heardVoice, health.secondsWithoutVoice < 1 {
            warning = false
            return .recovered
        }
        let quiet = !health.heardVoice && health.secondsRecording >= Self.noVoiceWarning
        let wentSilent = health.hadSignal && onlyZeros
        if !warning, quiet || wentSilent {
            warning = true
            return .warnNoVoice
        }
        return .none
    }
}

/// The alert a speaker hears when Hum is not getting their voice, or a press was not taken.
@MainActor
enum MicAlert {
    static func play() {
        NSSound(named: "Basso")?.play()
    }
}
