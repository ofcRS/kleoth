import Foundation

/// The pages of the Settings window, in sidebar order (design
/// `docs/plans/2026-12-23-redesign.md` §4.9). The raw value is what
/// `storageKey` remembers.
public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case overview, general, meetings, summaries, dictation, aiAndKeys, automations, permissions

    /// The UserDefaults key of the page Settings opens on.
    public static let storageKey = "dev.kleoth.settings.page"

    /// The page for a remembered value. One of the pages up to 0.10.0 opens
    /// the page its settings moved to; anything else opens the Overview.
    public init(stored: String?) {
        self = switch stored {
        case "afterMeeting": .automations
        case "aiApps", "accounts": .aiAndKeys
        case "microphone": .general
        case "screenRecording": .permissions
        default: stored.flatMap(SettingsPage.init(rawValue:)) ?? .overview
        }
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: "Overview"
        case .general: "General"
        case .meetings: "Meetings"
        case .summaries: "Summaries"
        case .dictation: "Dictation"
        case .aiAndKeys: "AI and Keys"
        case .automations: "Automations"
        case .permissions: "Permissions"
        }
    }

    /// The sidebar's SF Symbol.
    public var symbol: String {
        switch self {
        case .overview: "checklist"
        case .general: "gearshape"
        case .meetings: "person.2.wave.2"
        case .summaries: "text.alignleft"
        case .dictation: "mic"
        case .aiAndKeys: "key"
        case .automations: "bolt"
        case .permissions: "hand.raised"
        }
    }
}

/// A section Settings can scroll to. The case itself is the section's `.id(_:)`.
public enum SettingsAnchor: Hashable, Sendable {
    case transcription, liveCheck, covers, provider, keys, aiApps
    case automation(AfterMeetingAction), permission(Permission)

    public var page: SettingsPage {
        switch self {
        case .transcription, .liveCheck: .meetings
        case .covers: .summaries
        case .provider, .keys, .aiApps: .aiAndKeys
        case .automation: .automations
        case .permission: .permissions
        }
    }
}
