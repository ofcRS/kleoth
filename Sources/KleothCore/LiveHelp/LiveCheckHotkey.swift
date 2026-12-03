import Foundation

/// When the "Check that" shortcut is held (design §3.8): only while a meeting
/// records with the feature on, never in a demo launch, and never on the
/// recording shortcut's keys (one press would ask and stop the meeting; and
/// letting go of the shared key would unregister the recording shortcut too).
/// Outside a meeting nothing is grabbed system-wide.
public enum LiveCheckHotkey {
    public enum State: Sendable, Equatable {
        /// Not registered.
        case off
        /// Registered: a press asks.
        case on
        /// Not registered: the shortcut is the recording shortcut's. Settings says so.
        case collides
    }

    /// Generic over the shortcut type, which lives in the app's shortcut library.
    public static func state<Shortcut: Equatable>(
        enabled: Bool, meetingRecording: Bool, demo: Bool, shortcut: Shortcut?, recordShortcut: Shortcut?
    ) -> State {
        guard enabled, !demo else { return .off }
        if let shortcut, shortcut == recordShortcut { return .collides }
        guard meetingRecording, shortcut != nil else { return .off }
        return .on
    }
}
