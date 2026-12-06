import Foundation

/// The four things Kleoth can do with a finished meeting (design
/// `docs/plans/2026-12-06-after-meeting.md`). The raw values are the keys of
/// `actions.json` and the CLI's `--action` values: never rename them.
public enum AfterMeetingAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case notes, reminders, webhook, command

    public var id: String { rawValue }

    /// The order a meeting's actions run in (design §2): fast and local first,
    /// a command (which may take its whole timeout) last.
    public static let runOrder: [AfterMeetingAction] = [.notes, .reminders, .webhook, .command]

    /// The name the meeting page, Settings and the CLI show.
    public var title: String {
        switch self {
        case .notes: "Notes folder"
        case .reminders: "Reminders"
        case .webhook: "Webhook"
        case .command: "Command"
        }
    }
}

/// "After a meeting": the user's choices, parsed from the flat string config
/// (`config.json` for the CLI, the Keychain overlay in the app), the
/// `LiveCheckSettings` way. Every action is a strict `"true"` opt-in: an absent
/// key is off, so an update opts nobody in.
public struct AfterMeetingSettings: Sendable, Equatable {
    // Run a command (§5).
    public var commandEnabled: Bool
    /// As typed; ``commandURL`` expands `~`.
    public var commandPath: String
    public var commandTimeoutSeconds: Int

    // Reminders (§6).
    public var remindersEnabled: Bool
    /// An `EKCalendar` identifier; empty = the "Kleoth" list, made when first needed.
    public var remindersList: String
    /// Every action item, not only the user's own and unassigned ones.
    public var remindersEveryone: Bool

    // A note in a notes folder (§7).
    public var notesEnabled: Bool
    public var notesFolder: String
    public var notesFileName: String
    public var notesTranscript: Bool

    // Webhook (§8). The secret is a credential: the app keeps it in the
    // Keychain item, the CLI reads it from config.json like the API keys.
    public var webhookEnabled: Bool
    public var webhookURL: String
    public var webhookTranscript: Bool
    public var webhookSecret: String

    public static let defaultTimeoutSeconds = 120
    public static let timeoutRange = 5...3600
    public static let defaultFileName = "{date} {title}"
    public static let defaultListTitle = "Kleoth"

    public init(
        commandEnabled: Bool = false,
        commandPath: String = "",
        commandTimeoutSeconds: Int = AfterMeetingSettings.defaultTimeoutSeconds,
        remindersEnabled: Bool = false,
        remindersList: String = "",
        remindersEveryone: Bool = false,
        notesEnabled: Bool = false,
        notesFolder: String = "",
        notesFileName: String = AfterMeetingSettings.defaultFileName,
        notesTranscript: Bool = false,
        webhookEnabled: Bool = false,
        webhookURL: String = "",
        webhookTranscript: Bool = false,
        webhookSecret: String = ""
    ) {
        self.commandEnabled = commandEnabled
        self.commandPath = commandPath
        self.commandTimeoutSeconds = commandTimeoutSeconds
        self.remindersEnabled = remindersEnabled
        self.remindersList = remindersList
        self.remindersEveryone = remindersEveryone
        self.notesEnabled = notesEnabled
        self.notesFolder = notesFolder
        self.notesFileName = notesFileName
        self.notesTranscript = notesTranscript
        self.webhookEnabled = webhookEnabled
        self.webhookURL = webhookURL
        self.webhookTranscript = webhookTranscript
        self.webhookSecret = webhookSecret
    }

    /// The stored key names, in one place for the app's Keychain overlay.
    public enum Key {
        public static let command = "after_meeting_command"
        public static let commandPath = "after_meeting_command_path"
        public static let commandTimeoutSeconds = "after_meeting_command_timeout_seconds"
        public static let reminders = "after_meeting_reminders"
        public static let remindersList = "after_meeting_reminders_list"
        public static let remindersEveryone = "after_meeting_reminders_everyone"
        public static let notes = "after_meeting_notes"
        public static let notesFolder = "after_meeting_notes_folder"
        public static let notesFileName = "after_meeting_notes_file_name"
        public static let notesTranscript = "after_meeting_notes_transcript"
        public static let webhook = "after_meeting_webhook"
        public static let webhookURL = "after_meeting_webhook_url"
        public static let webhookTranscript = "after_meeting_webhook_transcript"
        /// A secret: never printed, logged or written to `actions.json`.
        public static let webhookSecret = "after_meeting_webhook_secret"
        public static let all = [
            command, commandPath, commandTimeoutSeconds,
            reminders, remindersList, remindersEveryone,
            notes, notesFolder, notesFileName, notesTranscript,
            webhook, webhookURL, webhookTranscript, webhookSecret,
        ]

        /// The switch that turns `action` on.
        public static func enabled(_ action: AfterMeetingAction) -> String {
            switch action {
            case .notes: notes
            case .reminders: reminders
            case .webhook: webhook
            case .command: command
            }
        }
    }

    /// Parses the flat config. Strings are trimmed; a timeout out of range is
    /// clamped, an unparsable one is the default; a blank file-name pattern is
    /// the default.
    public static func load(config: [String: String]) -> AfterMeetingSettings {
        func text(_ key: String) -> String {
            (config[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func on(_ key: String) -> Bool { text(key) == "true" }
        var timeout = defaultTimeoutSeconds
        if let parsed = Int(text(Key.commandTimeoutSeconds)) {
            timeout = min(max(parsed, timeoutRange.lowerBound), timeoutRange.upperBound)
        }
        let pattern = text(Key.notesFileName)
        return AfterMeetingSettings(
            commandEnabled: on(Key.command),
            commandPath: text(Key.commandPath),
            commandTimeoutSeconds: timeout,
            remindersEnabled: on(Key.reminders),
            remindersList: text(Key.remindersList),
            remindersEveryone: on(Key.remindersEveryone),
            notesEnabled: on(Key.notes),
            notesFolder: text(Key.notesFolder),
            notesFileName: pattern.isEmpty ? defaultFileName : pattern,
            notesTranscript: on(Key.notesTranscript),
            webhookEnabled: on(Key.webhook),
            webhookURL: text(Key.webhookURL),
            webhookTranscript: on(Key.webhookTranscript),
            webhookSecret: text(Key.webhookSecret)
        )
    }

    /// These settings as the flat config they load from.
    public var config: [String: String] {
        func flag(_ value: Bool) -> String { value ? "true" : "false" }
        return [
            Key.command: flag(commandEnabled), Key.commandPath: commandPath,
            Key.commandTimeoutSeconds: String(commandTimeoutSeconds),
            Key.reminders: flag(remindersEnabled), Key.remindersList: remindersList,
            Key.remindersEveryone: flag(remindersEveryone),
            Key.notes: flag(notesEnabled), Key.notesFolder: notesFolder, Key.notesFileName: notesFileName,
            Key.notesTranscript: flag(notesTranscript),
            Key.webhook: flag(webhookEnabled), Key.webhookURL: webhookURL,
            Key.webhookTranscript: flag(webhookTranscript), Key.webhookSecret: webhookSecret,
        ]
    }

    /// What the app stores for a field the user cleared (review item 9): the
    /// Keychain item drops an empty string, and an absent key would let
    /// `config.json`'s value show through again. Read back as empty.
    public static let clearedValue = " "

    /// These settings (`config.json`'s) with `values` (the app's Keychain
    /// entries, only the keys it has) on top: every key the app set wins,
    /// "false" and a cleared field (``clearedValue``) included; a key the app
    /// never set shows `config.json`'s value (the convention of every other
    /// key: how a headless install is configured).
    public func overlaid(with values: [String: String]) -> AfterMeetingSettings {
        AfterMeetingSettings.load(config: config.merging(values) { _, new in new })
    }

    /// Whether `action`'s switch is on.
    public func isEnabled(_ action: AfterMeetingAction) -> Bool {
        switch action {
        case .notes: notesEnabled
        case .reminders: remindersEnabled
        case .webhook: webhookEnabled
        case .command: commandEnabled
        }
    }

    /// The actions that are on, in ``AfterMeetingAction/runOrder``.
    public var enabledActions: [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter(isEnabled)
    }

    /// The command's program, `~` expanded; nil when no path is set or it is
    /// not a full path (never resolved against the current folder).
    public var commandURL: URL? {
        AfterMeetingCommand.executableURL(path: commandPath)
    }

    /// The notes folder, `~` expanded; nil when none is set or it is not a
    /// full path.
    public var notesFolderURL: URL? {
        let path = (notesFolder.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Why the notes folder cannot be used as set (none, or not a full
    /// path); nil when it can be tried.
    public var notesFolderProblem: String? {
        let typed = notesFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return "No notes folder is set: choose one in Settings → After a Meeting." }
        guard notesFolderURL != nil else { return "The notes folder must be a full path (\(typed))." }
        return nil
    }
}
