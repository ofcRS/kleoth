import Foundation

/// The texts of a meeting's page. Before changing one that says who gets
/// something, read the code that sends it: it must be true.
public enum MeetingText {
    // MARK: - Something is sent

    /// What `Summarizer.buildUserContent` puts in the request, and to whom; nil
    /// when the summary is written on this Mac or there is no AI.
    /// `personalContext`: the setting is on. `spellings`: there are some
    /// (`PersonalDictionaryStore.sentTerms`).
    public static func summaryGoes(to ai: AIInUse, localServer: URL, personalContext: Bool, spellings: Bool) -> String? {
        guard let name = ai.name, !ai.isOnThisMac(localServer: localServer) else { return nil }
        var sent = ["The transcript", "title", "people's names"]
        if spellings { sent.append("your spellings") }
        if personalContext { sent.append("personal context") }
        return "\(sent.dropLast().joined(separator: ", ")) and \(sent[sent.count - 1]) go to \(name)."
    }

    /// `offered`: a button for the Cloud is there. `again`: Try Again of a
    /// failed Cloud transcription.
    public enum CloudLine: Sendable, Equatable { case offered(hasKey: Bool), again }

    /// What a new summary or transcript sends and sets off, one line each.
    /// `obstacle`: why no summary can be written now; then nothing follows.
    /// The Cloud gets the sound and the spellings (`ScribeOptions.meeting`).
    public static func newSummary(ai: AIInUse, localServer: URL, personalContext: Bool, spellings: Bool, obstacle: String?, cloud: CloudLine?,
                                  runs: [AfterSummaryStep]) -> [String] {
        let obstacle = obstacle ?? (ai == .notSetUp ? SettingsText.noAISetUp : nil)
        let summary = obstacle == nil
            ? summaryGoes(to: ai, localServer: localServer, personalContext: personalContext, spellings: spellings) : nil
        let sound = spellings ? "the sound and your spellings" : "the sound"
        var lines: [String] = []
        switch cloud {
        case .offered(hasKey: true)?:
            lines.append("Fully Transcribe in the Cloud \(summary == nil ? "sends" : "also sends") \(sound) to ElevenLabs.")
        case .offered(hasKey: false)?: lines.append(SettingsText.cloudKeyMissing)
        case .again?: lines.append("Sends \(sound) to ElevenLabs again.")
        case nil: break
        }
        if let obstacle { return lines + [obstacle] }
        lines.append(summary ?? "The summary is written on this Mac.")
        if !runs.isEmpty {
            lines.append("Then runs: \(runs.map { title(of: $0, sceneBy: summary == nil ? nil : ai.name) }.joined(separator: ", ")).")
        }
        return lines
    }

    /// `sceneBy`: the AI that gets the text a cover's scene is written from,
    /// when it leaves this Mac. Said only where it isn't the one that draws.
    private static func title(of step: AfterSummaryStep, sceneBy ai: String?) -> String {
        guard case .cover = step, let ai, step.title != "Cover by \(ai)" else { return step.title }
        return "\(step.title) (\(ai) gets the text for its scene)"
    }

    /// The same lines for a menu, which gets as wide as its longest one: one
    /// over 84 characters (about 520 pt) is split after a sentence, else at a
    /// comma, else at a space.
    public static func menuLines(_ lines: [String]) -> [String] {
        lines.flatMap { line in
            var parts: [String] = [], rest = Substring(line)
            while rest.count > 84 {
                let start = rest.prefix(84)
                guard let end = (start.range(of: ". ", options: .backwards) ?? start.range(of: ", ", options: .backwards))?.upperBound
                    ?? start.lastIndex(of: " ").map(rest.index(after:))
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

    public static func owner(_ owner: MeetingPageFacts.Owner) -> String {
        switch owner {
        case .you: you
        case .nobody: noOwner
        case .named(let name): name
        }
    }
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

    /// The slim bar's button.
    public static let backToTitle = "Back to the title"

    // MARK: - Find

    public static let findOnPage = "Find in this meeting", notFound = "Not found"
    public static let nextMatch = "Next", previousMatch = "Previous", closeFind = "Close"
    public static func match(_ number: Int, of count: Int) -> String { "\(number) of \(count)" }

    /// A title that waited to be saved, while the meeting got another one.
    public static func titleNotUsed(_ title: String) -> String { "Your title “\(title)” wasn't used. The meeting was renamed elsewhere." }

    // MARK: - A running call

    public static func callTitle(_ time: String) -> String { "Meeting at \(time)" }
    public static func callLine(since time: String, app: String?, people: [String]) -> String {
        ["Since \(time)", app, people.isEmpty ? nil : people.joined(separator: ", ")].compactMap { $0 }.joined(separator: " · ")
    }
    public static let them = "Them", macSound = "This Mac's sound", saving = "Saving…"
    public static let noMicrophoneSound = "No sound from your microphone."
    /// For VoiceOver: a side, its device or app, and the last second.
    public static func level(_ name: String, device: String?, hasSound: Bool) -> String {
        [name, device, hasSound ? "sound" : "no sound"].compactMap { $0 }.joined(separator: ", ")
    }
    public static let checkedDuringCall = "Checked during this call"
    public static func answers(_ count: Int) -> String { "\(count) \(count == 1 ? "answer" : "answers")" }
    public static func pressToCheck(_ keys: String) -> String { "Press \(keys) to check something" }
    public static func lastTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = DayTitle(now: now, calendar: calendar, locale: locale)
        return "Last time: \(days.relative(date)?.lowercased() ?? days.date(date))"
    }
    public static let noOpenTasks = "No open tasks."
    public static func savedIn(_ folder: String) -> String { "Saved in “\(folder)”, not in your meetings folder." }
    public static let openCall = "Open the call", stopRecording = "Stop recording"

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
