/// The quit waits for every capture still saving: a meeting and a screen
/// recording may both run when the user quits, and both must be saved
/// (`AppDelegate.applicationShouldTerminate`).
///
/// Each capture is handed the closure ``expect()`` returns and calls it once
/// when its files are closed — at once when it was not running. ``arm()``
/// is called after every capture was asked: false means nothing is left to
/// wait for (quit now, `reply` is never called); true means the app waits and
/// `reply` runs once, when the last capture calls in. A capture that finishes
/// before `arm()` never triggers `reply` early: AppKit must have been told to
/// wait (`.terminateLater`) before `NSApp.reply(toApplicationShouldTerminate:)`.
@MainActor
public final class TerminationJoin {
    private var pending = 0
    private var armed = false
    private var replied = false
    private let reply: @MainActor () -> Void

    public init(reply: @escaping @MainActor () -> Void) {
        self.reply = reply
    }

    /// One more capture to wait for. The returned closure counts once,
    /// however often it is called.
    public func expect() -> @MainActor () -> Void {
        pending += 1
        let once = Once()
        return { [self] in
            guard once.first() else { return }
            pending -= 1
            replyIfDone()
        }
    }

    /// Every capture has been asked. Returns whether the quit waits.
    public func arm() -> Bool {
        armed = true
        guard pending > 0 else {
            replied = true   // quitting now: nothing may reply later
            return false
        }
        return true
    }

    private func replyIfDone() {
        guard armed, pending == 0, !replied else { return }
        replied = true
        reply()
    }

    /// True the first time only.
    @MainActor private final class Once {
        private var done = false
        func first() -> Bool {
            defer { done = true }
            return !done
        }
    }
}
