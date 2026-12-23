import Foundation

/// The after-meeting settings plus what readiness depends on outside them
/// (the app's Reminders access). Pure: the app, the CLI and the tests decide
/// with it; the app's worker, History's mark and the meeting page all go
/// through ``readyActions``, never `AfterMeetingSettings.enabledActions`.
public struct AfterMeetingSetup: Sendable, Equatable {
    public var settings: AfterMeetingSettings
    /// Full access to Reminders as the app sees it now. The CLI passes false:
    /// Reminders never run there.
    public var remindersAccess: Bool
    /// Check that's settings: "Your agent" goes over its ssh connection
    /// (host, project, provider, model, ssh options), whether Check that
    /// itself is on or not.
    public var liveCheck: LiveCheckSettings

    public init(settings: AfterMeetingSettings, remindersAccess: Bool = false, liveCheck: LiveCheckSettings = LiveCheckSettings()) {
        self.settings = settings
        self.remindersAccess = remindersAccess
        self.liveCheck = liveCheck
    }

    /// `action`'s state: off, ready, or on and missing something.
    public func readiness(_ action: AfterMeetingAction) -> FeatureReadiness {
        guard settings.isEnabled(action) else { return .off }
        if let need = missing(action) { return .needs(need) }
        return .ready
    }

    /// The actions that are on AND have what they need, in run order.
    public var readyActions: [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter { readiness($0).isReady }
    }

    /// `action`'s state as Settings shows it: the prompt also needs an AI that
    /// can write summaries. Only shown: what runs is ``readyActions``, or an AI
    /// that is away for a moment would silently skip the prompt.
    public func shownReadiness(_ action: AfterMeetingAction, hasAI: Bool) -> FeatureReadiness {
        let readiness = readiness(action)
        return action == .prompt && readiness.isReady && !hasAI ? .needs("Needs a working AI") : readiness
    }

    /// What `action` lacks to run at all, whatever its switch says (the CLI's
    /// `--action` runs a named action that is off); nil when nothing. Checks
    /// the values, plus one look at the program: a file that is there and can
    /// never run (a folder, not executable) is a wrong value, like the turn-on
    /// check that refuses it (review §14 item 7). A folder or program that is
    /// gone from disk (a volume not mounted) is a real failure at run time,
    /// with its own line.
    public func missing(_ action: AfterMeetingAction) -> String? {
        switch action {
        case .notes:
            let typed = settings.notesFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed.isEmpty { return "Needs a folder" }
            if settings.notesFolderURL == nil { return "Needs a full folder path" }
            return nil
        case .reminders:
            return remindersAccess ? nil : "Needs access to Reminders"
        case .webhook:
            let typed = settings.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AfterMeetingWebhook.problem(with: typed) != nil else { return nil }
            guard !typed.isEmpty, let url = URL(string: typed), url.scheme != nil, !(url.host ?? "").isEmpty else {
                return "Needs a webhook URL"
            }
            return "Needs an https:// URL"
        case .agent:
            return AfterMeetingAgent.problem(settings: settings, connection: liveCheck)
        case .prompt:
            let typed = settings.promptText.trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? "Needs a prompt" : nil
        case .command:
            let typed = settings.commandPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed.isEmpty { return "Needs a program" }
            guard let url = AfterMeetingCommand.executableURL(path: typed) else { return "Needs a full path to the program" }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
               isDirectory.boolValue || !FileManager.default.isExecutableFile(atPath: url.path) {
                return "Needs a program that can run"
            }
            return nil
        }
    }

    /// Whether `line` is one of the "not set" failures Kleoth up to 0.7.2
    /// recorded for an action that was on without its value (or without
    /// access to Reminders). Such an entry is shown as never run, leaves no
    /// History mark and does not count as run; the file itself is never
    /// rewritten. Any other failure is a real one.
    public static func isSetupFailure(_ line: String?) -> Bool {
        guard let line = line?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return false }
        return setupFailureStems.contains { line.hasPrefix($0) }
    }

    /// The opening words of every such line (`AfterMeetingSettings.notesFolderProblem`,
    /// `AfterMeetingWebhook.problem(with:)`, `AfterMeetingCommand.problem(path:)`,
    /// `AfterMeetingReminders`' missing access).
    static let setupFailureStems = [
        "No notes folder is set",
        "The notes folder must be a full path",
        "No webhook URL is set",
        "The webhook URL isn't a URL",
        "The webhook URL must start with https://",
        "No command is set",
        "The command must be a full path",
        "Kleoth has no access to Reminders",
    ]
}

extension AfterMeetingEntry {
    /// A failed round that only said a value was missing (``AfterMeetingSetup/isSetupFailure(_:)``).
    public var isSetupFailure: Bool {
        state == .failed && AfterMeetingSetup.isSetupFailure(lastError)
    }
}
