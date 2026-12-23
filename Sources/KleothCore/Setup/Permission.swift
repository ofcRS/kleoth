import Foundation

/// What Kleoth asks macOS for, in the order Settings lists it.
public enum Permission: String, CaseIterable, Sendable {
    case microphone, callAudio, accessibility, screenRecording, calendar, reminders

    public enum State: Sendable, Equatable {
        case allowed, notAsked, refused
        /// macOS doesn't tell: always so for call audio.
        case unknown
    }

    public enum Button: Sendable { case allow, openSystemSettings }

    public var title: String {
        switch self {
        case .microphone: "Microphone"
        case .callAudio: "Call audio"
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        }
    }

    /// Its list in System Settings → Privacy & Security. Call audio is on the Screen Recording page.
    public var systemSettings: URL {
        let pane = switch self {
        case .microphone: "Microphone"
        case .callAudio, .screenRecording: "ScreenCapture"
        case .accessibility: "Accessibility"
        case .calendar: "Calendars"
        case .reminders: "Reminders"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
    }

    /// macOS asks once. After a refusal only System Settings can change it, and
    /// an app that never asked is not in its list. For Accessibility macOS
    /// tells neither, so both are offered.
    public func buttons(_ state: State) -> [Button] {
        switch state {
        case .allowed: []
        case _ where self == .accessibility: [.allow, .openSystemSettings]
        case .notAsked: [.allow]
        case .refused: [.openSystemSettings]
        case .unknown: [.allow, .openSystemSettings]
        }
    }
}

/// Whether dictation can work: off, or the first thing it lacks.
public enum DictationSetup {
    public static func readiness(isOn: Bool, hasKey: Bool, isTrusted: Bool) -> FeatureReadiness {
        guard isOn else { return .off }
        guard hasKey else { return .needs("Needs an ElevenLabs key") }
        return isTrusted ? .ready : .needs("Needs Accessibility access")
    }
}
