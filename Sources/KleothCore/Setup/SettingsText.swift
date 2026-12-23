import Foundation

/// The AI a text names as the one that gets something.
public enum AIInUse: Sendable, Equatable {
    /// Still being looked up, or found but not usable now.
    case unnamed
    /// There is none that can do the task.
    case notSetUp
    case named(AIProvider)

    /// `result` is what the detector and the settings came to for `task`; nil
    /// while still looking. After a failure the pick is named when it can do
    /// the task, since it gets the text once it works.
    public init(_ result: Result<ProviderFactory.Selection, ProviderError>?, pick: AIProvider?, for task: AIProvider.Task) {
        switch result {
        case nil:
            self = .unnamed
        case .success(let selection)?:
            self = .named(selection.provider)
        case .failure(let error)?:
            if let pick, pick.supports(task) {
                self = .named(pick)
            } else {
                self = error == .noProvider ? .notSetUp : .unnamed
            }
        }
    }

    /// The name inside a sentence; nil when there is none to name.
    var name: String? {
        switch self {
        case .unnamed: "your AI"
        case .notSetUp: nil
        case .named(.openRouter): "OpenRouter"
        case .named(.localServer): "your local server"
        case .named(.claudeCode): "Claude Code"
        case .named(.codex): "Codex"
        case .named(.appleOnDevice): "Apple's on-device AI"
        }
    }
}

/// The short texts of Settings, the welcome window and the notices, as
/// functions of the settings they follow (design
/// `docs/plans/2026-12-23-redesign.md` §3.2, §3.3). A caption has at most 14
/// words; one that says something is sent at most 30, naming what goes and to
/// whom. Before changing one, read the code it describes: it must be true.
public enum SettingsText {
    // MARK: - Captions

    public static let dictationShortcut = "Double-tap to go hands-free. Needs Apple's keyboard."
    /// "Usually": a short dictation in the middle of a sentence, or over a
    /// selection, goes to the AI all the same (`PolishGate`).
    public static let shortDictations = "Off: under \(DictationDefaults.minimumWordsToPolish) words and in chats, the text usually stays as heard."
    public static let accessibility = "Needed to hear the shortcut and paste."
    public static let shortcutSilent = "Still silent? Quit and reopen Kleoth."
    public static let fnKey = "If fn opens emoji, set \"Press 🌐 key to\" to Do Nothing."
    public static let keptSound = "Sound kept if the background falls behind. Older sound is left out."
    public static let shortcutTaken = "Also the record shortcut. Pick another."
    public static let agentMachine = "Where your agent runs, and its project."
    public static let agentMachineShared = "Where your agent runs, and its project. Shared with Check that."
    public static let webhookAddress = "https, or http on this Mac."
    public static let webhookSecret = "Signs each request. Kept in your Keychain."
    public static let promptTurnOn = "Runs on every meeting after its summary."
    public static let noteFolder = "Each meeting's note goes here."
    public static let commandFile = "A script or program to run after each meeting."
    public static let onDeviceModel = "Runs on this Mac. Downloaded once, 626 MB."
    public static let language = "Pick one if the guess is wrong."
    public static let coversOff = "Draws a picture for each meeting."
    public static let randomLook = "Skips the last two looks and prefers the ones you rate well."
    /// Only people of recorded meetings' events (`PeopleDirectory`), not the whole calendar.
    public static let peopleFiles = "Writes a file for each person in your meetings' calendar events. Your notes stay."
    public static let previewEmpty = "Nothing to send."
    public static let previewSample = "A sample. Nothing was sent."
    public static let keys = "Kept in your Keychain, never logged."
    public static let usage = "Totals of your accounts. Covers and Your prompt are added up by Kleoth."
    public static let usageWithoutKey = "Add a key to see usage."
    public static let outputFolder = "Each meeting has its own folder."
    public static let microphone = "For everything Kleoth records. Automatic follows macOS."
    public static let updates = "Asks before it installs, and waits for recordings to finish."
    public static let screenRecording = "macOS may ask again each month. A Bluetooth headset sounds worse while recording."
    public static let screenRecordingNotAllowed = "Allow it, then quit and reopen Kleoth."
    public static let temporaryCopy = "Move Kleoth to Applications first."
    public static let noTool = "This build has no `kleoth` tool."
    public static let askInNewSession = "Ask in a new session."
    public static let pasteJSON = "Paste it into the app's MCP settings."
    public static let noMeetings = "No meetings yet."
    public static let worksOffline = "Transcribes on this Mac. After the first time, no internet needed."

    public static func coverEngine(_ engine: CoverEngine) -> String {
        switch engine {
        case .codex: "Uses your ChatGPT plan."
        case .openRouter: "Billed to OpenRouter."
        case .localServer: "Drawn on your server."
        }
    }

    // MARK: - Something is sent

    public static let backgroundTranscription = "Sends the whole call's sound to ElevenLabs, also when you never press."
    public static let welcome = "Records meetings and transcribes them on this Mac. For a summary, the transcript goes to your AI."
    public static let tryAgainCloud = "Sends the sound to ElevenLabs again."

    /// `ais`: the summary AI, and the dictation AI when dictation is on.
    public static func namesAndSpellings(_ ais: [AIInUse]) -> String {
        var names: [String] = []
        for name in ais.compactMap(\.name) where !names.contains(name) { names.append(name) }
        let base = "One per line. The first \(Keyterms.maxTerms) go to ElevenLabs, which costs slightly more"
        guard let last = names.last else { return base + "." }
        guard names.count > 1 else { return base + ", and to \(last)." }
        return base + ", " + names.dropLast().map { "to \($0)" }.joined(separator: ", ") + " and to \(last)."
    }

    /// Everything `LiveCheckPrompt.preparation` puts in the message.
    public static func prepareAtStart(contextFile: Bool) -> String {
        let what = contextFile ? "people, event notes and context file" : "people and event notes"
        return "Sends the title, start time, call app, \(what) to your agent. Makes a thread for every meeting."
    }

    public static func reminders(everyone: Bool) -> String {
        let whose = everyone ? "everyone's tasks" : "your tasks and those without an owner"
        return "Adds \(whose), each with the meeting's title, date and link. The list may sync with iCloud."
    }

    /// "Details": the title, start time, length, language, link and id (`AfterMeetingWebhook.body`).
    public static func webhook(transcript: Bool) -> String {
        let what = transcript ? "summary, tasks and full transcript" : "summary and tasks"
        return "Sends the meeting's details, people, \(what) to your URL."
    }

    public static func summaryModel(_ ai: AIInUse) -> String {
        guard let name = ai.name else { return "No AI is set up. Choose one in Accounts." }
        return "The transcript goes to \(name). Choose the AI in Accounts."
    }

    /// The summary AI writes the scene, the engine draws it.
    public static func covers(engine: CoverEngine, summaryAI: AIInUse) -> String {
        guard let writer = summaryAI.name else { return "No AI is set up, so no cover can be drawn." }
        let drawer = switch engine {
        case .localServer: AIInUse.named(.localServer).name
        case .codex: AIInUse.named(.codex).name
        case .openRouter: AIInUse.named(.openRouter).name
        }
        let reads = "\(sentenceStart(writer)) gets the title, summary, tasks, nearby covers and your comments"
        let scene = "the scene, with product, project and company names."
        // One AI for both has read the names in the title and summary: they are taken out of the scene only.
        guard let drawer, drawer != writer else {
            return "\(reads), and \(scene) Only the scene has participants' names taken out."
        }
        return "\(reads). \(sentenceStart(drawer)) gets \(scene) Only participants' names are taken out."
    }

    public static func coverRating(summaryAI: AIInUse) -> String {
        guard let name = summaryAI.name else {
            return "Stars choose the looks. Your words stay on this Mac until an AI is set up."
        }
        return "Stars choose the looks. Your words go to \(name) with the next covers."
    }

    public static func calendarCard(summaryAI: AIInUse) -> String {
        "Names meetings from your calendar. " + eventGoes(to: summaryAI)
    }

    /// The welcome window's calendar row.
    public static func welcomeCalendar(summaryAI: AIInUse) -> String {
        "Names each meeting from its event and lists today's next calls in the menu. " + eventGoes(to: summaryAI)
    }

    private static func eventGoes(to summaryAI: AIInUse) -> String {
        guard let name = summaryAI.name else {
            return "With an AI set up, the title and people's names go to it for each summary."
        }
        return "The title and people's names go to \(name) for each summary."
    }

    /// The welcome window: who gets a summary's transcript and a dictation's
    /// words. Not every AI does both (Codex writes summaries only).
    /// `readsField`: "Use the text around the cursor" is on.
    public static func welcomeAI(summary: AIInUse, dictation: AIInUse, readsField: Bool) -> String {
        var words = "your dictated words"
        switch dictation {
        case .named(let provider) where !provider.supportsDictationContext: break
        default: if readsField { words += " and the text around the cursor" }
        }
        return switch (summary.name, dictation.name) {
        case (nil, nil):
            "Summaries and dictation cleanup need an AI: add an OpenRouter key in Settings, or install Ollama or Claude Code."
        case let (summary?, dictation?) where summary == dictation:
            "\(sentenceStart(summary)) gets the transcript for the summary, and \(words) for cleanup. Change it in Settings → Accounts."
        case let (summary?, dictation?):
            "The transcript goes to \(summary) for the summary, \(words) to \(dictation) for cleanup. Change it in Settings → Accounts."
        case let (summary?, nil):
            "The transcript goes to \(summary) for the summary. Dictation cleanup has no AI yet: see Settings → Accounts."
        case let (nil, dictation?):
            "\(sentenceStart(dictation)) gets \(words) for cleanup. Summaries have no AI yet: see Settings → Accounts."
        }
    }

    // MARK: - Messages

    public static func filesIn(folder: String) -> String { "No account needed. Your files are in \(folder)." }

    public static func welcomeDone(folder: String) -> String {
        "Kleoth is in the menu bar. Meetings are saved in \(folder)."
    }

    public static func settingsUnreadable(reason: String) -> String {
        "\(reason) Click Allow Access, then Always Allow."
    }

    public static let settingsUnreadableNow = "Recording works. Dictation and automatic steps wait."
    public static let settingsBroken = "Kleoth can't decode its settings and leaves them alone. To start over, delete \"dev.kleoth\" in Keychain Access and reopen Kleoth."
    public static let changeNotSaved = "Used until Kleoth quits. Try Again saves it."

    public static func meetingElsewhere(name: String, folder: String, reason: String) -> String {
        "\(name) was saved in \(folder). \(reason)"
    }

    public static let removeTranscript = "Remove the transcript and summary? The audio stays."

    public static func removeTranscripts(_ count: Int) -> String {
        count == 1 ? removeTranscript : "Remove the transcripts and summaries of \(count) meetings? The audio stays."
    }

    public static let removeGoesToTrash = "Every saved version goes to the Trash, also one from the Cloud."
    public static let noAI = "No summary. No AI is set up."
    public static let noAISetUp = "No AI is set up."
    /// `ai`: the one found at the click, which the page had not named.
    public static func receiverChanged(_ ai: AIInUse) -> String {
        "The transcript would go to \(ai.name ?? "your AI"). Try Again sends it."
    }
    public static let waiting = "Waiting for its turn."
    public static let cloudKeyMissing = "Add an ElevenLabs key in Settings first."
    public static let openRouterKeyMissing = "OpenRouter has no API key. Add it in Settings → Accounts."

    private static func sentenceStart(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }
}
