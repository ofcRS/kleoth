import Foundation

/// The texts of a meeting's page. Before changing one that says who gets
/// something, read the code that sends it: it must be true.
public enum MeetingText {
    // MARK: - Something is sent

    /// What `Summarizer.buildUserContent` puts in the request, and to whom; nil
    /// when the summary is written on this Mac or there is no AI.
    /// `personalContext`: the setting is on.
    public static func summaryGoes(to ai: AIInUse, localServer: URL, personalContext: Bool) -> String? {
        guard let name = ai.name, !ai.isOnThisMac(localServer: localServer) else { return nil }
        return personalContext
            ? "The transcript, title, people's names and personal context go to \(name)."
            : "The transcript, title and people's names go to \(name)."
    }

    /// `offered`: a button for the Cloud is there. `again`: Try Again of a
    /// failed Cloud transcription.
    public enum CloudLine: Sendable, Equatable { case offered(hasKey: Bool), again }

    /// What a new summary or transcript sends and sets off, one line each.
    /// `obstacle`: why no summary can be written now; then nothing follows.
    /// `runs`: the titles of the `AfterSummaryStep`s.
    public static func newSummary(ai: AIInUse, localServer: URL, personalContext: Bool, obstacle: String?, cloud: CloudLine?,
                                  runs: [String]) -> [String] {
        var lines: [String] = []
        switch cloud {
        case .offered(hasKey: true)?: lines.append("Fully Transcribe in the Cloud also sends the sound to ElevenLabs.")
        case .offered(hasKey: false)?: lines.append(SettingsText.cloudKeyMissing)
        case .again?: lines.append(SettingsText.tryAgainCloud)
        case nil: break
        }
        if let obstacle = obstacle ?? (ai == .notSetUp ? SettingsText.noAISetUp : nil) { return lines + [obstacle] }
        lines.append(summaryGoes(to: ai, localServer: localServer, personalContext: personalContext) ?? "The summary is written on this Mac.")
        if !runs.isEmpty { lines.append("Then runs: \(runs.joined(separator: ", ")).") }
        return lines
    }

    /// The same lines for a menu, which gets as wide as its longest one: one
    /// over 84 characters (about 520 pt) is split at a comma, else at a space.
    public static func menuLines(_ lines: [String]) -> [String] {
        lines.flatMap { line in
            var parts: [String] = [], rest = Substring(line)
            while rest.count > 84 {
                let start = rest.prefix(84)
                guard let end = start.range(of: ", ", options: .backwards)?.upperBound ?? start.lastIndex(of: " ").map(rest.index(after:))
                else { break }
                parts.append(rest[..<end].trimmingCharacters(in: .whitespaces))
                rest = rest[end...]
            }
            return parts + [String(rest)]
        }
    }

    /// `AfterMeetingReminders.draft`. "Its owner": when it isn't the user.
    public static let addOneToReminders = "Adds this task with its owner and due date, and the meeting's title, date and link. The list may sync with iCloud."

    // MARK: - States

    public static let notTranscribed = "Not transcribed."
    public static let noSound = "No sound was found."
    public static let noSummary = "No summary."
    public static let summaryUnreadable = "The summary can't be read."
    public static let transcriptUnreadable = "The transcript can't be read."
    public static let noWords = "No words were heard."

    // MARK: - Title

    public static let renameWhileBusy = "This meeting is being worked on. Rename it when that is done."

    public static func notRenamed(_ reason: String) -> String { "Not renamed: \(reason)" }

    // MARK: - Tasks

    public static let you = "You"
    public static let noOwner = "No owner"
    public static let ticksUnreadable = "Ticks can't be read."

    public static func openTasks(_ count: Int) -> String { count == 0 ? "All done" : "\(count) open" }

    public static func tickNotSaved(_ reason: String) -> String { "The tick wasn't saved: \(reason)" }

    public static func remindersAdded(_ added: Int, alreadyThere: Int, list: String) -> String {
        guard added > 0 else { return "Already in \"\(list)\"." }
        guard alreadyThere > 0 else { return "Added \(added) to \"\(list)\"." }
        return "Added \(added) to \"\(list)\", \(alreadyThere) \(alreadyThere == 1 ? "was" : "were") already there."
    }

    /// `isReminders`: what runs for this meeting now is Reminders.
    public static func remindersBusy(isReminders: Bool) -> String {
        isReminders ? "Reminders is busy. Try again." : "Another automation runs for this meeting. Try again soon."
    }

    public static let remindersNotAllowed = "Kleoth has no access to Reminders."

    public static func remindersFailed(_ reason: String) -> String { "Not added: \(reason)" }

    // MARK: - Cover

    public static func coverDrawing(hasPicture: Bool) -> String { hasPicture ? "Drawing a new cover…" : "Drawing a cover…" }

    /// `reason`: with or without the words `CoverDrawing` puts before it.
    public static func coverFailed(_ reason: String, hasPicture: Bool) -> String {
        let prefix = CoverDrawing.failurePrefix
        return "\(hasPicture ? "No new cover" : "No cover"): \(reason.hasPrefix(prefix) ? String(reason.dropFirst(prefix.count)) : reason)"
    }

    /// A cover that was `skipped` as sensitive.
    public static let coverSkipped = "None. The meeting looked personal."

    // MARK: - More

    /// `meta.json`'s `summary_provider` (none: OpenRouter) and `model`; nil
    /// when neither says anything.
    public static func writtenBy(provider: String?, model: String?) -> String? {
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let writer = provider.map { AIProvider(rawValue: $0) } ?? (model.isEmpty ? nil : .openRouter)
        let parts = [writer.flatMap { AIInUse.named($0).name }, model.isEmpty ? nil : model].compactMap { $0 }
        return parts.isEmpty ? nil : "Written by \(parts.joined(separator: ", "))"
    }

    /// `cover.json`'s `engine` and `style`; a look of an older version isn't named.
    public static func drawnBy(engine: String?, look: String?) -> String? {
        let look = look.flatMap(CoverStyle.init(rawValue:))?.displayName
        let drawer = engine.flatMap(CoverEngine.init(rawValue:)).map { $0 == .localServer ? "your local server" : $0.displayName }
        guard let drawer else { return look }
        return look.map { "\($0), drawn by \(drawer)" } ?? "Drawn by \(drawer)"
    }

    /// The button of a time, for VoiceOver and its help.
    public static func playFrom(_ seconds: Double) -> String { "Play from \(ClockTime.text(seconds))" }
}
