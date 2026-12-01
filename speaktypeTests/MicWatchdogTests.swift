import XCTest
@testable import speaktype

/// The watchdog behind "Can't hear you": a dead microphone must be noticed within seconds,
/// and real dictation (with pauses, quiet starts, slow headsets) must never be interrupted.
final class MicWatchdogTests: XCTestCase {

    /// Feeds a simulated take, 0.25 s per tick, and returns the actions in order (without `.none`).
    private func run(
        seconds: TimeInterval,
        health: (_ t: TimeInterval, _ restarted: TimeInterval?) -> CaptureHealth
    ) -> [(TimeInterval, MicWatchdog.Action)] {
        var watchdog = MicWatchdog()
        var restartedAt: TimeInterval?
        var actions: [(TimeInterval, MicWatchdog.Action)] = []
        var t: TimeInterval = 0.25
        while t <= seconds {
            let action = watchdog.next(health(t, restartedAt))
            if action == .restart { restartedAt = t }
            if action != .none { actions.append((t, action)) }
            t += 0.25
        }
        return actions
    }

    private func health(
        _ t: TimeInterval, buffersSince: TimeInterval? = nil, signalSince: TimeInterval? = nil,
        voiceSince: TimeInterval? = nil, heardVoice: Bool = false, hadSignal: Bool = true,
        gatedMic: Bool = false, isWriting: Bool = true
    ) -> CaptureHealth {
        CaptureHealth(
            secondsRecording: t,
            secondsWithoutBuffers: buffersSince ?? 0,
            secondsWithoutSignal: signalSince ?? 0,
            secondsWithoutVoice: voiceSince ?? t,
            heardVoice: heardVoice,
            hadSignal: hadSignal,
            deviceSendsZerosWhenQuiet: gatedMic,
            isWriting: isWriting)
    }

    func testGatedMicrophonePausesAreNotAlarms() {
        // A mic known to send exact zeros when quiet: speech, a 5 s pause of zeros, speech.
        let actions = run(seconds: 20) { t, _ in
            if t < 4 { return self.health(t, voiceSince: 0, heardVoice: true, gatedMic: true) }
            if t < 9 { return self.health(t, signalSince: t - 4, voiceSince: t - 4, heardVoice: true, gatedMic: true) }
            return self.health(t, voiceSince: 0, heardVoice: true, gatedMic: true)
        }
        XCTAssertEqual(actions.map(\.1), [])
    }

    func testRecordingFileThatStopsWritingFailsAtOnce() {
        let actions = run(seconds: 5) { t, _ in
            self.health(t, voiceSince: 0, heardVoice: true, isWriting: t < 2)
        }
        XCTAssertEqual(actions.map(\.1), [.fail])
        XCTAssertEqual(actions[0].0, 2, accuracy: 0.01)
    }

    func testDeadMicrophoneIsRepairedThenReportedWithinSeconds() {
        // No buffers ever arrive, even after the rebuild (whose clock starts over).
        let actions = run(seconds: 10) { t, restarted in
            let since = t - (restarted ?? 0)
            return self.health(t, buffersSince: since, signalSince: since, hadSignal: false)
        }
        XCTAssertEqual(actions.map(\.1), [.restart, .fail])
        XCTAssertEqual(actions[0].0, MicWatchdog.noBuffersRestart, accuracy: 0.01)
        XCTAssertLessThanOrEqual(actions[1].0, 5, "a dead mic must be reported within 5 seconds")
    }

    func testMutedMicrophoneDeliveringZerosIsCaught() {
        let actions = run(seconds: 10) { t, restarted in
            self.health(t, signalSince: t - (restarted ?? 0), hadSignal: false)
        }
        XCTAssertEqual(actions.map(\.1), [.restart, .fail])
        XCTAssertLessThanOrEqual(actions[1].0, 7)
    }

    func testHeadsetSendingZerosWhileConnectingIsLeftAlone() {
        // Two seconds of exact zeros, then normal audio.
        let actions = run(seconds: 10) { t, _ in
            t < 2 ? self.health(t, signalSince: t, hadSignal: false)
                : self.health(t, voiceSince: t < 2.5 ? t : 0, heardVoice: t >= 2.5)
        }
        XCTAssertEqual(actions.map(\.1), [])
    }

    func testRebuildThatBringsAudioBackStaysQuiet() {
        // Dead until the rebuild, then the speaker is heard right away.
        let actions = run(seconds: 30) { t, restarted in
            guard let restarted else { return self.health(t, buffersSince: t, signalSince: t, hadSignal: false) }
            let voice = t - restarted >= 0.5
            return self.health(t, voiceSince: voice ? 0 : t, heardVoice: voice)
        }
        XCTAssertEqual(actions.map(\.1), [.restart])
    }

    func testQuietMicrophoneWarnsOnceAndRecoversWhenVoiceArrives() {
        // Buffers with room noise flow, but nothing reaches speech level for 9 s. A live mic is
        // never rebuilt (that would drop audio); the speaker is told instead.
        let actions = run(seconds: 20) { t, _ in
            t < 9 ? self.health(t) : self.health(t, voiceSince: 0, heardVoice: true)
        }
        XCTAssertEqual(actions.map(\.1), [.warnNoVoice, .recovered])
        XCTAssertEqual(actions[0].0, MicWatchdog.noVoiceWarning, accuracy: 0.01)
    }

    func testMicrophoneMutedMidDictationWarnsAndRecovers() {
        // Speech, then exact zeros from 10 s to 16 s (muted elsewhere), then speech again.
        let actions = run(seconds: 25) { t, _ in
            if t < 10 { return self.health(t, voiceSince: 0, heardVoice: true) }
            if t < 16 { return self.health(t, signalSince: t - 10, voiceSince: t - 10, heardVoice: true) }
            return self.health(t, voiceSince: 0, heardVoice: true)
        }
        XCTAssertEqual(actions.map(\.1), [.warnNoVoice, .recovered])
    }

    func testNormalDictationWithLongPausesIsNeverInterrupted() {
        // Speech in the first second, then a 40-second pause to think.
        let actions = run(seconds: 45) { t, _ in
            self.health(t, voiceSince: max(0, t - 1), heardVoice: t >= 0.5)
        }
        XCTAssertEqual(actions.map(\.1), [])
    }

    func testSlowBluetoothStartIsNotRestarted() {
        // A headset that needs 1.5 s before its first buffer.
        let actions = run(seconds: 10) { t, _ in
            t < 1.5 ? self.health(t, buffersSince: t, signalSince: t, hadSignal: false)
                : self.health(t, voiceSince: t < 2 ? t : 0, heardVoice: t >= 2)
        }
        XCTAssertEqual(actions.map(\.1), [])
    }

    func testMicrophoneDroppingOutMidDictationStopsAndKeepsTheTake() {
        // Voice for 10 s, then buffers stop (headset disconnected) and never return. No rebuild:
        // the take already holds speech, so it is stopped and kept.
        let actions = run(seconds: 20) { t, _ in
            t < 10 ? self.health(t, voiceSince: 0, heardVoice: true)
                : self.health(t, buffersSince: t - 10, signalSince: t - 10, voiceSince: t - 10, heardVoice: true)
        }
        XCTAssertEqual(actions.map(\.1), [.fail])
        XCTAssertEqual(actions[0].0, 10 + MicWatchdog.noBuffersRestart, accuracy: 0.01)
    }
}
