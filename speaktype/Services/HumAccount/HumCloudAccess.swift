import Foundation

/// A thread-safe snapshot of whether Hum Cloud may take the next dictation or polish.
/// `HumAccount` (main actor) writes it; the transcription and polish code, which runs
/// anywhere, only reads it. Reading never touches the network or the Keychain.
nonisolated enum HumCloudAccess {
    struct State: Equatable {
        var signedIn = false
        /// The account's plan includes Hum Cloud and hours are left.
        var planAllowsCloud = false
        /// After a 402 or 403 Hum stays on the Mac's model until this date (or until the
        /// account says otherwise).
        var suspendedUntil: Date?
        /// Changes on every sign-in and sign-out. A Hum Cloud result carries the session it
        /// started in, so a late reply can never act on the next account.
        var session = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _state = State()

    static var state: State {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
    }

    static func isUsable(now: Date = .now) -> Bool {
        let s = state
        guard s.signedIn, s.planAllowsCloud else { return false }
        if let until = s.suspendedUntil, until > now { return false }
        return true
    }
}
