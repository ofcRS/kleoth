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

    /// Nothing leaves this Mac when it gets something. `localServer`: the
    /// server's address, which can be another machine's.
    public func isOnThisMac(localServer: URL) -> Bool {
        switch self {
        case .named(.appleOnDevice): true
        case .named(.localServer): localServer.isThisMac
        default: false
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
    public static let noteFolder = "Each meeting's note goes here."
    public static let commandFile = "A script or program to run after each meeting."
    public static let onDeviceModel = "Runs on this Mac. Downloaded once, 626 MB."
    public static let language = "Pick one if the guess is wrong."
    public static let coversOff = "Draws a picture for each meeting."
    public static let randomLook = "Skips the last two looks and prefers the ones you rate well."
    /// Only people of recorded meetings' events (`PeopleDirectory`), not the whole calendar.
    public static let peopleFiles = "One file per person from your meetings' invites. Your notes in them are kept."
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
    /// The name goes into new transcripts (`MeetingNaming.defaultSpeakerNames`), and with them to an AI.
    public static let userName = "Names you in new transcripts, also those an AI gets, and finds your tasks."
    public static let offerCalls = "Asks when an app starts using the microphone. Never records by itself."
    public static let modelNotDownloaded = "Not downloaded. Downloads by itself, at the latest for your first transcript."
    public static let elevenLabsKey = "For dictation, Cloud transcripts and Check that."
    public static let automations = "Each runs once per meeting, after a summary."
    public static let command = "Runs your program with the meeting's folder. It can do anything you can."
    public static let microphoneAccess = "For meetings, dictation and screen recordings."
    public static let callAudio = "To hear the other people in a call."
    public static let callAudioState = "macOS doesn't say whether it's allowed."
    public static let remindersAccess = "Adds tasks to a list. macOS has no smaller access."
    public static let worksOffline = "Transcribes on this Mac. After the first time, no internet needed."

    public static func coverEngine(_ engine: CoverEngine) -> String {
        switch engine {
        case .codex: "Uses your ChatGPT plan."
        case .openRouter: "Billed to OpenRouter."
        case .localServer: "Drawn on your server."
        }
    }

    /// The engine in the picker. One that can't draw says why, before it is
    /// picked; the server's address stays out, it is in `coverEngineState`.
    public static func coverEngineChoice(_ engine: CoverEngine, _ availability: ProviderAvailability?) -> String {
        guard case .unavailable(let reason)? = availability else { return engine.displayName }
        let short = engine == .localServer ? "no server" : reason.prefix(1).lowercased() + reason.dropFirst()
        return "\(engine.displayName) (\(short))"
    }

    /// The picked engine's state in the detector's words, and what to do when
    /// it can't draw. A missing key has a button beside it instead.
    public static func coverEngineState(_ engine: CoverEngine, _ availability: ProviderAvailability?) -> String {
        switch availability {
        case nil: return "…"
        case .available(let detail, _)?: return detail
        case .unavailable(let reason)?:
            switch (engine, reason) {
            case (.openRouter, _): return "\(reason)."
            case (.localServer, _): return "\(reason). Start it, or change the address."
            case (.codex, "Not installed"): return "\(reason). Install Codex and sign in."
            case (.codex, "Not signed in"): return "\(reason). Run codex login in Terminal."
            case (.codex, _): return "\(reason). Try codex login status in Terminal."
            }
        }
    }

    // MARK: - Something is sent

    public static let backgroundTranscription = "Sends the whole call's sound to ElevenLabs, also when you never press."
    public static let welcome = "Records meetings and transcribes them on this Mac. For a summary, the transcript goes to your AI."
    public static let tryAgainCloud = "Sends the sound to ElevenLabs again."
    public static let dictationTurnOn = "Dictation sends its sound to ElevenLabs, so it needs a key. Kept in your Keychain."
    /// `LiveCheckSettings.turnedOnValues`.
    public static let checkThatTurnOn = "Turns on Read up when the meeting starts and Transcribe during the call too. You can turn either off."
    /// `AIProvider.autoOrder`; Codex can't clean up a dictation.
    public static let openRouterKey = "For summaries, clean-up, covers and your prompt. Automatic uses it when it finds no local server or Claude Code, and for summaries no Codex."
    public static let aiApps = "They read your meetings on this Mac and send what they read to their own AI."
    public static let note = "Saves a Markdown file, which syncs if its folder does. A note you edited is never overwritten."
    public static let agent = "Sends each meeting, with the full transcript, to your T3 Code agent over SSH. The agent has full access."

    /// `ais`: the summary AI, and the dictation AI when dictation is on.
    public static func namesAndSpellings(_ ais: [AIInUse]) -> String {
        var names: [String] = []
        for name in ais.compactMap(\.name) where !names.contains(name) { names.append(name) }
        let base = "One per line. The first \(Keyterms.maxTerms) go to ElevenLabs (costs slightly more)"
        guard let last = names.popLast() else { return base + "." }
        return ([base] + names).joined(separator: ", ") + " and \(last)."
    }

    /// Everything `LiveCheckPrompt.preparation` puts in the message.
    public static func prepareAtStart(contextFile: Bool) -> String {
        let what = contextFile ? "people, event notes and context file" : "people and event notes"
        return "Sends the title, start time, call app, \(what) to your agent. Makes a thread for every meeting."
    }

    /// Off: all that turning it on sends, since that turns on `prepare` and
    /// the background too. On: what a press sends, and the whole call's sound
    /// while the background is on.
    public static func checkThat(on: Bool, background: Bool, contextFile: Bool) -> String {
        let readOnly = "Read-only is a request, not a lock."
        guard on else {
            let what = contextFile ? "title, people, notes and context file" : "title, people and notes"
            return "At each start your agent gets \(what), on a press the words. ElevenLabs gets the whole call's sound. \(readOnly)"
        }
        let what = contextFile ? "the words, invite and context file" : "the words and invite"
        return background
            ? "The whole call's sound goes to ElevenLabs. A press sends \(what) to your agent. \(readOnly)"
            : "A press sends the last minutes of sound to ElevenLabs, and \(what) to your agent. \(readOnly)"
    }

    public static func calendar(summaryAI: AIInUse) -> String { eventGoes(to: summaryAI) }

    /// Meetings are transcribed on this Mac; the summary that follows sends the transcript.
    public static func transcribeEveryMeeting(summaryAI: AIInUse, localServer: URL) -> String {
        guard let name = summaryAI.name else { return "On this Mac. No AI is set up, so no summary." }
        guard !summaryAI.isOnThisMac(localServer: localServer) else { return "On this Mac, and the summary too." }
        return "On this Mac. Then the transcript goes to \(name) for the summary."
    }

    /// The sections of `PersonalContextPrompt`.
    public static func personalContext(summaryAI: AIInUse) -> String {
        let to = summaryAI.name ?? "your AI, once one is set up"
        return "Also sends your profile, your notes about the people, when you met them, event notes and up to three earlier meetings to \(to)."
    }

    /// None: no summary is written either, and that is what starts the prompt.
    public static func prompt(summaryAI: AIInUse) -> String {
        guard let name = summaryAI.name else { return "No AI is set up, so it won't run until you choose one in AI and Keys." }
        return "Sends the summary and transcript to \(name) with your prompt."
    }

    public static func dictation(ai: AIInUse, localServer: URL) -> String {
        "Speak and release. " + dictationGoes(to: ai, localServer: localServer)
    }

    /// Who gets a dictation: the Dictation page and the Overview say the same.
    static func dictationGoes(to ai: AIInUse, localServer: URL) -> String {
        let sound = "The sound goes to ElevenLabs"
        guard let name = ai.name else { return "\(sound). No AI is set up, so the text is pasted as heard." }
        return ai.isOnThisMac(localServer: localServer)
            ? "\(sound). The text stays on this Mac."
            : "\(sound), the text to \(name)."
    }

    /// `AIProvider.supportsDictationContext`: the others never get the text in the field.
    public static func textAround(ai: AIInUse) -> String {
        guard let name = ai.name else {
            return "No AI is set up. OpenRouter and Claude Code would get your selection and nearby text."
        }
        if case .named(let provider) = ai, !provider.supportsDictationContext {
            return "\(sentenceStart(name)) gets only your words. OpenRouter and Claude Code would get the nearby text too."
        }
        return "Sends your selection and nearby text to \(name). Never from password fields."
    }

    public static func reminders(everyone: Bool) -> String {
        let whose = everyone ? "everyone's tasks, with owner," : "your tasks and those without an owner, with"
        return "Adds \(whose) due date, meeting title, date and link. The list may sync with iCloud. Ticks in Kleoth don't change it."
    }

    /// "Details": the title, start time, length, language, link and id (`AfterMeetingWebhook.body`).
    public static func webhook(transcript: Bool) -> String {
        let what = transcript ? "summary, tasks and full transcript" : "summary and tasks"
        return "Sends the meeting's details, people, \(what) to your URL."
    }

    public static func summaryModel(_ ai: AIInUse) -> String {
        guard let name = ai.name else { return "No AI is set up. Choose one in AI and Keys." }
        return "The transcript goes to \(name)."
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
        default: if readsField { words += " and the nearby text" }
        }
        return switch (summary.name, dictation.name) {
        case (nil, nil):
            "Summaries and dictation cleanup need an AI: add an OpenRouter key in Settings, or install Ollama or Claude Code."
        case let (summary?, dictation?) where summary == dictation:
            "\(sentenceStart(summary)) gets the transcript for the summary, and \(words) for cleanup. Change it in Settings → AI and Keys."
        case let (summary?, dictation?):
            "The transcript goes to \(summary) for the summary, \(words) to \(dictation) for cleanup. Change it in Settings → AI and Keys."
        case let (summary?, nil):
            "The transcript goes to \(summary) for the summary. Dictation cleanup has no AI yet: see Settings → AI and Keys."
        case let (nil, dictation?):
            "\(sentenceStart(dictation)) gets \(words) for cleanup. Summaries have no AI yet: see Settings → AI and Keys."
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
    public static let needsAI = "Needs a working AI"

    /// Why the AI can't be used, in a few words: what to do about it is on
    /// the page where it is set up (`ProviderStatus.footerText`).
    public static func aiProblem(_ error: ProviderError) -> String {
        guard error != .noProvider else { return String(noAISetUp.dropLast()) }
        let whole = error.localizedDescription
        let end = [". ", " — "].compactMap { whole.range(of: $0)?.lowerBound }.min() ?? whole.endIndex
        let short = whole[..<end]
        return String(short.hasSuffix(".") ? short.dropLast() : short)
    }

    public static let serverURLUnusable = "This address can't be used. The last one stays."

    /// Core Audio refused to say which apps use the microphone; `code` is its own.
    public static func callDetectionFailed(_ code: String) -> String {
        "Kleoth can't see which app uses the microphone (\(code))."
    }

    /// `ai`: the one found at the click, which the page had not named.
    public static func receiverChanged(_ ai: AIInUse) -> String {
        "The transcript would go to \(ai.name ?? "your AI"). Try Again sends it."
    }
    public static let waiting = "Waiting for its turn."
    public static let cloudKeyMissing = "Add an ElevenLabs key in Settings first."
    public static let openRouterKeyMissing = "OpenRouter has no API key. Add it in Settings → AI and Keys."

    private static func sentenceStart(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }
}
