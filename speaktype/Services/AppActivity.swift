import AppKit

/// Knows whether Hum is in the middle of something a restart would interrupt.
/// Automatic updates ask it before they replace and reopen the app.
@MainActor
final class AppActivity {
    static let shared = AppActivity()

    /// Finished work still counts for a moment, so its result is saved before a restart.
    static let settleTime: TimeInterval = 10

    private var running = 0
    private var lastFinished = Date.distantPast

    /// Runs `work` and counts it as busy until it returns or throws.
    func track<T>(_ work: () async throws -> T) async rethrows -> T {
        running += 1
        defer {
            running -= 1
            lastFinished = Date()
        }
        return try await work()
    }

    /// A recording just stopped. Its file is still being written and is not in History yet.
    func recordingStopped() {
        lastFinished = Date()
    }

    func hasTrackedWork(now: Date = Date()) -> Bool {
        running > 0 || now.timeIntervalSince(lastFinished) < Self.settleTime
    }

    /// Dictation, a meeting, a transcription, a summary or a model download is going on.
    var isBusy: Bool {
        AudioRecordingService.shared.isMicBusy
            || MeetingRecorder.shared.active
            || !HistoryService.shared.retryingItemIDs.isEmpty
            || ModelDownloadService.shared.isDownloading.values.contains(true)
            || hasTrackedWork()
    }

    /// Something the user is saying, or that is being written out right now. Unlike `isBusy`
    /// this leaves out meetings (saved when Hum quits), downloads and a stuck microphone.
    var isDictating: Bool {
        AudioRecordingService.shared.isRecordingOrStarting || hasTrackedWork()
            || (!MeetingRecorder.shared.active && !HistoryService.shared.retryingItemIDs.isEmpty)
    }

    /// A dialog is open, or the cursor is in a text field with something in it.
    static var hasUnfinishedInput: Bool {
        NSApp.modalWindow != nil || NSApp.windows.contains { window in
            // While Hum is hidden (⌘H) its windows don't count as visible, but still hold text.
            guard window.isVisible || window.isMiniaturized || NSApp.isHidden else { return false }
            if window.attachedSheet != nil { return true }
            guard let text = window.firstResponder as? NSTextView else { return false }
            return text.isEditable && !text.string.isEmpty
        }
    }

    /// Seconds since the last key press, click or mouse move anywhere on this Mac.
    static var secondsSinceUserInput: TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
