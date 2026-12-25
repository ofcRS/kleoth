/// The texts of Kleoth's window around the meeting page.
public enum WindowText {
    public static let title = "Kleoth", open = "Open Kleoth"
    public static let library = "Library", meetings = "Meetings", dictations = "Dictations", screenRecordings = "Screen recordings"
    public static let unfinished = "Unfinished", notTranscribed = "Not transcribed", repeating = "Repeating"
    public static let onlyForYou = "Only with Tasks for You"
    public static let onlyForYouHelp = "Open tasks for you, last \(MeetingList.daysForYou) days"

    // MARK: - The list

    public static let noMeetingsForYou = "No meetings with tasks for you."
    public static let selectMeeting = "Select a meeting."
    public static func folderUnreadable(_ path: String) -> String { "Kleoth can't read the folder \(path)." }
    public static func noMeetingFound(_ words: String) -> String { "No meeting has “\(words)” in its title, summary or transcript." }
    public static let noScreenRecordings = "No screen recordings yet. Record the screen from the pill or the menu bar."
    public static func noScreenRecordingFound(_ words: String) -> String { "No screen recording has “\(words)” in its title or transcript." }
    public static func several(_ count: Int) -> String { "\(count) meetings" }

    // MARK: - Transcribing several

    public static func transcribeAll(_ count: Int) -> String {
        count == 1 ? "Transcribe On-device" : "Transcribe All \(count) On-device"
    }

    /// `count`: those without a transcript, of `selected` ones.
    public static func transcribe(_ count: Int, of selected: Int) -> String {
        count == selected ? "Transcribe On-device" : "Transcribe \(count) On-device"
    }

    public static func transcribeQuestion(_ count: Int) -> String {
        count == 1 ? "Transcribe this meeting on this Mac?" : "Transcribe \(count) meetings on this Mac?"
    }

    /// `lines`: those of `MeetingText.newSummary`, for all of them together.
    public static func transcribeMessage(_ lines: [String], count: Int, runs: [AfterSummaryStep]) -> String {
        var lines = lines
        if count > 1 { lines.insert("One after another. For each:", at: 0) }
        if runs.contains(.cover(.openRouter)) {
            lines.append("\(count == 1 ? "The" : "Each") cover is billed to your OpenRouter account.")
        }
        return lines.joined(separator: "\n")
    }

    /// What follows the summary of any of them, each once: the cover, then the actions in their order.
    public static func runs(_ all: [[AfterSummaryStep]]) -> [AfterSummaryStep] {
        let steps = all.joined()
        return Array(steps.filter { if case .cover = $0 { true } else { false } }.prefix(1))
            + AfterMeetingAction.runOrder.filter { steps.contains(.action($0)) }.map { .action($0) }
    }

    // MARK: - Dictations

    public static let noDictations = "No dictations yet. Hold fn and shift to start."
    public static let dictationIsOff = "Dictation is off."
    public static func noDictationFound(_ words: String) -> String { "No dictation has “\(words)” in it." }
    /// Try Again of a dictation without a text.
    public static let tryAgain = "The cloud gets the sound (ElevenLabs). The text is copied to the clipboard when it's ready."
    public static let tryAgainOnDevice = "The sound stays on this Mac. The first time downloads about 600 MB."
    public static func deleteDictations(_ count: Int) -> String {
        count == 1 ? "Delete this dictation?" : "Delete \(count) dictations?"
    }
    public static let deleteWarning = "Dictations don't go to the Trash. This can't be undone."
    public static let deleteWarningWithSound = "Dictations don't go to the Trash. This can't be undone. The saved sound goes to the Trash."
}
