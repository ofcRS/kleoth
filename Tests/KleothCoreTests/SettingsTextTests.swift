import Foundation
import Testing
@testable import KleothCore

/// The short texts of Settings and the welcome window: their length, and that
/// each names who gets something and nobody else.
@Suite struct SettingsTextTests {
    static let summaryAIs: [AIInUse] = [
        .unnamed, .notSetUp, .named(.openRouter), .named(.localServer), .named(.claudeCode), .named(.codex),
    ]

    /// Codex can't clean up a dictation, Apple's can't write a summary.
    static let dictationAIs: [AIInUse] = [
        .unnamed, .notSetUp, .named(.openRouter), .named(.localServer), .named(.claudeCode), .named(.appleOnDevice),
    ]
    static let here = URL(string: "http://localhost:11434/v1")!
    static let there = URL(string: "http://devbox.example.test:11434/v1")!

    func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Every text that sends nothing. A text missing here is a text without a test.
    static var captions: [String] {
        [SettingsText.shortDictations, SettingsText.accessibility, SettingsText.shortcutSilent,
         SettingsText.fnKey, SettingsText.keptSound, SettingsText.shortcutTaken, SettingsText.agentMachine,
         SettingsText.agentMachineShared, SettingsText.worksOffline, SettingsText.waiting, SettingsText.cloudKeyMissing,
         SettingsText.openRouterKeyMissing, SettingsText.noAISetUp, SettingsText.receiverChanged(.named(.claudeCode)),
         SettingsText.webhookAddress, SettingsText.webhookSecret, SettingsText.noteFolder,
         SettingsText.commandFile, SettingsText.onDeviceModel, SettingsText.language, SettingsText.coversOff,
         SettingsText.randomLook, SettingsText.peopleFiles, SettingsText.previewEmpty, SettingsText.previewSample,
         SettingsText.keys, SettingsText.usage, SettingsText.usageWithoutKey, SettingsText.outputFolder,
         SettingsText.microphone, SettingsText.updates, SettingsText.screenRecording, SettingsText.screenRecordingNotAllowed,
         SettingsText.temporaryCopy, SettingsText.noTool, SettingsText.askInNewSession, SettingsText.pasteJSON,
         SettingsText.noMeetings, SettingsText.userName, SettingsText.offerCalls, SettingsText.modelNotDownloaded,
         SettingsText.elevenLabsKey, SettingsText.automations, SettingsText.command, SettingsText.microphoneAccess,
         SettingsText.callAudio, SettingsText.callAudioState, SettingsText.callDetectionFailed("-50"), SettingsText.serverURLUnusable, SettingsText.remindersAccess]
            + CoverEngine.allCases.map(SettingsText.coverEngine) + coverStates
    }

    /// What `ProviderDetector` says of an engine that can't draw.
    static let engineProblems: [(CoverEngine, String)] = [
        (.openRouter, "No API key"), (.codex, "Not installed"), (.codex, "Not signed in"), (.codex, "Did not answer"),
        (.localServer, "No server at http://localhost:11434"), (.localServer, "Not detected"),
    ]

    static var coverStates: [String] {
        engineProblems.map { SettingsText.coverEngineState($0, .unavailable(reason: $1)) }
    }

    /// The state keeps the detector's words whole and says what to do; the
    /// picker's item is short.
    @Test func anEngineThatCannotDrawSaysWhyAndWhatToDo() {
        #expect(Self.coverStates == [
            "No API key.",      // beside Add Key…
            "Not installed. Install Codex and sign in.",
            "Not signed in. Run codex login in Terminal.",
            "Did not answer. Try codex login status in Terminal.",
            "No server at http://localhost:11434. Start it, or change the address.",
            "Not detected. Start it, or change the address.",
        ])
        #expect(Self.engineProblems.map { SettingsText.coverEngineChoice($0, .unavailable(reason: $1)) } == [
            "OpenRouter (no API key)", "Codex (not installed)", "Codex (not signed in)", "Codex (did not answer)",
            "Local server (no server)", "Local server (no server)",
        ])
    }

    @Test func anEngineThatCanDrawKeepsItsDetail() {
        for engine in CoverEngine.allCases {
            let ready = ProviderAvailability.available(detail: "Ollama at gpu-box:11434 · run ollama pull x/flux2-klein")
            #expect(SettingsText.coverEngineState(engine, ready) == "Ollama at gpu-box:11434 · run ollama pull x/flux2-klein")
            #expect(SettingsText.coverEngineChoice(engine, ready) == engine.displayName)
            // Still being looked up: nothing is claimed.
            #expect(SettingsText.coverEngineChoice(engine, nil) == engine.displayName)
        }
        #expect(SettingsText.coverEngineState(.codex, nil) == "…")
    }

    /// The button beside "Written by" leads to AI and Keys; only without an AI does the line say so.
    @Test func writtenByNamesTheReceiverOnly() {
        #expect(SettingsText.summaryModel(.named(.claudeCode)) == "The transcript goes to Claude Code.")
        #expect(SettingsText.summaryModel(.notSetUp) == "No AI is set up. Choose one in AI and Keys.")
    }

    static let messages: [String] = [
        SettingsText.settingsBroken, SettingsText.settingsUnreadableNow, SettingsText.changeNotSaved,
        SettingsText.removeTranscript, SettingsText.removeTranscripts(3), SettingsText.removeGoesToTrash,
        SettingsText.noAI, SettingsText.filesIn(folder: "~/Kleoth"), SettingsText.welcomeDone(folder: "~/Kleoth"),
    ]

    @Test func captionsHaveAtMostFourteenWords() {
        for text in Self.captions { #expect(words(text) <= 14, "\(text)") }
    }

    @Test func textsThatSendHaveAtMostThirtyWords() {
        for (text, _) in Self.sending { #expect(words(text) <= 30, "\(text)") }
    }

    @Test func messagesHaveAtMostThirtyWords() {
        for text in Self.messages { #expect(words(text) <= 30, "\(text)") }
    }

    // MARK: - Who gets it

    static let receivers = ["ElevenLabs", "OpenRouter", "Claude Code", "Codex", "local server", "Apple's on-device AI",
                            "your AI", "their own AI", "your agent", "T3 Code agent", "your URL", "iCloud"]

    /// What a text must call `ai`; nil when there is none to name.
    static func receiver(_ ai: AIInUse) -> String? {
        switch ai {
        case .unnamed: "your AI"
        case .notSetUp: nil
        case .named(.openRouter): "OpenRouter"
        case .named(.localServer): "local server"
        case .named(.claudeCode): "Claude Code"
        case .named(.codex): "Codex"
        case .named(.appleOnDevice): "Apple's on-device AI"
        }
    }

    static func receiver(_ engine: CoverEngine) -> String {
        switch engine {
        case .localServer: "local server"
        case .codex: "Codex"
        case .openRouter: "OpenRouter"
        }
    }

    /// Each sending text with exactly the receivers it must name, for every
    /// combination of the settings it follows.
    static let sending: [(String, Set<String>)] = everyCombination()

    static func everyCombination() -> [(String, Set<String>)] {
        var rows: [(String, Set<String>)] = [
            (SettingsText.backgroundTranscription, ["ElevenLabs"]),
            (SettingsText.welcome, ["your AI"]),
            (SettingsText.dictationTurnOn, ["ElevenLabs"]),
            (SettingsText.aiApps, ["their own AI"]),
            (SettingsText.agent, ["T3 Code agent"]),
            (SettingsText.note, []),
            // Named beside the switches it turns on, whose lines name who gets what.
            (SettingsText.checkThatTurnOn, []),
            // The field's own label names OpenRouter; these are what Automatic tries before it.
            (SettingsText.openRouterKey, ["local server", "Claude Code", "Codex"]),
        ]
        let spellings: [[AIInUse]] = [[]] + summaryAIs.map { [$0] } + [
            [.named(.openRouter), .named(.appleOnDevice)], [.named(.claudeCode), .named(.openRouter)],
            [.named(.codex), .named(.codex)], [.notSetUp, .named(.appleOnDevice)],
        ]
        for ais in spellings {
            rows.append((SettingsText.namesAndSpellings(ais), Set(["ElevenLabs"] + ais.compactMap(receiver))))
        }
        for on in [false, true] {
            rows.append((SettingsText.prepareAtStart(contextFile: on), ["your agent"]))
            rows.append((SettingsText.reminders(everyone: on), ["iCloud"]))
            rows.append((SettingsText.webhook(transcript: on), ["your URL"]))
            for (background, contextFile) in [(false, false), (false, true), (true, false), (true, true)] {
                rows.append((SettingsText.checkThat(on: on, background: background, contextFile: contextFile),
                             ["ElevenLabs", "your agent"]))
            }
        }
        for ai in dictationAIs {
            let one = Set([receiver(ai)].compactMap { $0 })
            for server in [here, there] {
                rows.append((SettingsText.dictation(ai: ai, localServer: server),
                             ai.isOnThisMac(localServer: server) ? ["ElevenLabs"] : one.union(["ElevenLabs"])))
            }
        }
        for ai in [AIInUse.unnamed, .named(.openRouter), .named(.claudeCode)] {
            rows.append((SettingsText.textAround(ai: ai), Set([receiver(ai)].compactMap { $0 })))
        }
        for ai in summaryAIs {
            let one = Set([receiver(ai)].compactMap { $0 })
            rows.append((SettingsText.summaryModel(ai), one))
            rows.append((SettingsText.coverRating(summaryAI: ai), one))
            rows.append((SettingsText.calendarCard(summaryAI: ai), one))
            rows.append((SettingsText.welcomeCalendar(summaryAI: ai), one))
            rows.append((SettingsText.calendar(summaryAI: ai), one))
            rows.append((SettingsText.prompt(summaryAI: ai), one))
            // "to your AI, once one is set up"
            rows.append((SettingsText.personalContext(summaryAI: ai), ai == .notSetUp ? ["your AI"] : one))
            for server in [here, there] {
                rows.append((SettingsText.transcribeEveryMeeting(summaryAI: ai, localServer: server),
                             ai.isOnThisMac(localServer: server) ? [] : one))
            }
            for engine in CoverEngine.allCases {
                rows.append((SettingsText.covers(engine: engine, summaryAI: ai),
                             ai == .notSetUp ? [] : one.union([receiver(engine)])))
            }
        }
        return rows
    }

    @Test func everyReceiverIsNamedAndNoOther() {
        for (text, expected) in Self.sending {
            #expect(Set(Self.receivers.filter { text.localizedCaseInsensitiveContains($0) }) == expected, "\(text)")
        }
    }

    /// Codex writes summaries and cannot clean up a dictation.
    @Test func theWelcomeWindowNamesTheAIOfEachTask() {
        func line(_ summary: AIInUse, _ dictation: AIInUse, readsField: Bool = true) -> String {
            SettingsText.welcomeAI(summary: summary, dictation: dictation, readsField: readsField)
        }
        #expect(line(.named(.codex), .notSetUp)
            == "The transcript goes to Codex for the summary. Dictation cleanup has no AI yet: see Settings → AI and Keys.")
        #expect(line(.named(.codex), .named(.openRouter))
            == "The transcript goes to Codex for the summary, your dictated words and the nearby text to OpenRouter for cleanup. Change it in Settings → AI and Keys.")
        #expect(line(.named(.claudeCode), .named(.claudeCode))
            == "Claude Code gets the transcript for the summary, and your dictated words and the nearby text for cleanup. Change it in Settings → AI and Keys.")
        #expect(line(.named(.claudeCode), .named(.claudeCode), readsField: false)
            == "Claude Code gets the transcript for the summary, and your dictated words for cleanup. Change it in Settings → AI and Keys.")
        // These never get the text around the cursor.
        #expect(line(.notSetUp, .named(.appleOnDevice))
            == "Apple's on-device AI gets your dictated words for cleanup. Summaries have no AI yet: see Settings → AI and Keys.")
        #expect(line(.named(.localServer), .named(.localServer))
            == "Your local server gets the transcript for the summary, and your dictated words for cleanup. Change it in Settings → AI and Keys.")
        #expect(line(.notSetUp, .notSetUp).contains("need an AI"))
        for summary in [AIInUse.unnamed, .notSetUp, .named(.localServer)] {
            for dictation in [AIInUse.unnamed, .notSetUp, .named(.openRouter)] {
                #expect(line(summary, dictation).split(separator: " ").count <= 30)
            }
        }
    }

    @Test func theSpellingsLineReadsAsAList() {
        let line = "One per line. The first 100 go to ElevenLabs (costs slightly more)"
        #expect(SettingsText.namesAndSpellings([.notSetUp]) == line + ".")
        #expect(SettingsText.namesAndSpellings([.named(.codex)]) == line + " and Codex.")
        #expect(SettingsText.namesAndSpellings([.named(.codex), .named(.claudeCode)]) == line + ", Codex and Claude Code.")
    }

    /// Without an AI there is no summary, and only a written summary starts the prompt.
    @Test func aPromptWithoutAnAISaysItWaits() {
        #expect(SettingsText.prompt(summaryAI: .notSetUp) == "No AI is set up, so it won't run until you choose one in AI and Keys.")
    }

    @Test func theSameReceiverIsNamedOnce() {
        let codex = AIInUse.named(.codex)
        for text in [SettingsText.namesAndSpellings([codex, codex]), SettingsText.covers(engine: .codex, summaryAI: codex)] {
            #expect(text.components(separatedBy: "Codex").count == 2, "\(text)")
        }
    }

    /// One AI that writes and draws reads the summary with everyone's names in
    /// it: the line must not say they are taken out of that.
    @Test func oneAIForBothStillGetsTheNamesInTheSummary() {
        let text = SettingsText.covers(engine: .codex, summaryAI: .named(.codex))
        #expect(text.hasSuffix("Only the scene has participants' names taken out."), "\(text)")
    }

    /// All that `CoverSceneWriter.userContent` holds: "other covers" are the nearby meetings' and this one's earlier ones.
    @Test func aCoverSaysAllTheSceneIsWrittenFrom() {
        #expect(SettingsText.covers(engine: .openRouter, summaryAI: .named(.codex))
            == "Codex gets the title, summary, tasks, other covers and your comments. OpenRouter gets the scene, with product, project and company names. Only participants' names are taken out.")
    }

    /// A line follows its switch: it says what goes now, no more and no less.
    @Test func aLineFollowsItsSwitch() {
        // All of `LiveCheckPrompt.meetingBlock`, and the context file when there is one.
        #expect(SettingsText.prepareAtStart(contextFile: true).hasPrefix(
            "Sends the title, start time, call app, people, event notes and context file to your agent."))
        #expect(SettingsText.prepareAtStart(contextFile: false).hasPrefix(
            "Sends the title, start time, call app, people and event notes to your agent."))
        // "Details": title, start time, length, language, link and id (`AfterMeetingWebhook.body`).
        #expect(SettingsText.webhook(transcript: true)
            == "Sends the meeting's details, people, summary, tasks and full transcript to your URL.")
        #expect(SettingsText.webhook(transcript: false)
            == "Sends the meeting's details, people, summary and tasks to your URL.")
        #expect(SettingsText.reminders(everyone: true).contains("everyone's tasks, with owner, due date"))
        for everyone in [true, false] {
            let text = SettingsText.reminders(everyone: everyone)
            #expect(text.contains("due date, meeting title, date and link") && text.hasSuffix("Ticks in Kleoth don't change it."))
        }
        #expect(SettingsText.reminders(everyone: false).contains("your tasks and those without an owner"))
    }

    @Test func staysOnThisMacOnlyWhenItDoes() {
        let (here, there) = (Self.here, Self.there)
        #expect(SettingsText.dictation(ai: .named(.localServer), localServer: here).contains("The text stays on this Mac."))
        #expect(SettingsText.dictation(ai: .named(.localServer), localServer: there).contains("the text to your local server"))
        #expect(SettingsText.dictation(ai: .named(.appleOnDevice), localServer: there).contains("stays on this Mac"))
        #expect(!SettingsText.transcribeEveryMeeting(summaryAI: .named(.localServer), localServer: there).contains("the summary too"))
        #expect(SettingsText.transcribeEveryMeeting(summaryAI: .named(.localServer), localServer: here)
            == "On this Mac, and the summary too.")
        #expect(SettingsText.dictation(ai: .notSetUp, localServer: here).hasSuffix("No AI is set up, so the text is pasted as heard."))
        for ai in Self.summaryAIs where ai != .named(.localServer) { #expect(!ai.isOnThisMac(localServer: here), "\(ai)") }
    }

    @Test func checkThatOffSaysEverythingTurningItOnSends() {
        #expect(LiveCheckSettings.turnedOnValues[LiveCheckSettings.Key.prepare] == "true")
        #expect(LiveCheckSettings.turnedOnValues[LiveCheckSettings.Key.backgroundTranscription] == "true")
        let off = SettingsText.checkThat(on: false, background: false, contextFile: true)
        for fact in ["At each start your agent gets", "title", "people", "notes", "context file", "on a press the words",
                     "ElevenLabs gets the whole call's sound", "Read-only is a request, not a lock."] {
            #expect(off.contains(fact), "\(fact)")
        }
        #expect(!SettingsText.checkThat(on: false, background: false, contextFile: false).contains("context file"))
    }

    @Test func checkThatOnFollowsTheBackgroundSwitch() {
        let press = SettingsText.checkThat(on: true, background: false, contextFile: true)
        #expect(press.hasPrefix("A press sends the last minutes of sound to ElevenLabs, and the words, invite and context file to your agent."))
        let whole = SettingsText.checkThat(on: true, background: true, contextFile: true)
        #expect(whole.hasPrefix("The whole call's sound goes to ElevenLabs. A press sends the words, invite and context file to your agent."))
        for background in [false, true] {
            let text = SettingsText.checkThat(on: true, background: background, contextFile: false)
            #expect(text.contains("the words and invite to your agent"), "\(text)")
        }
    }

    @Test func theOpenRouterLineSaysWhatAutomaticDoes() {
        let found: ProviderSnapshot = [.codex: .available(detail: ""), .openRouter: .available(detail: "")]
        #expect(ProviderResolver.resolve(task: .dictation, pick: nil, snapshot: found) == .provider(.openRouter, fellThroughFrom: nil))
        #expect(ProviderResolver.resolve(task: .summary, pick: nil, snapshot: found) == .provider(.codex, fellThroughFrom: nil))
        #expect(SettingsText.openRouterKey.contains("Automatic uses it when it finds no local server or Claude Code, and for summaries no Codex."))
    }

    @Test func theCursorTextIsClaimedOnlyForAnAIThatGetsIt() {
        #expect(SettingsText.textAround(ai: .named(.claudeCode)).hasPrefix("Sends your selection and nearby text to Claude Code."))
        #expect(SettingsText.textAround(ai: .named(.localServer)).hasPrefix("Your local server gets only your words."))
        #expect(!SettingsText.textAround(ai: .notSetUp).contains("Sends"))
        for ai in Self.dictationAIs { #expect(words(SettingsText.textAround(ai: ai)) <= 30, "\(ai)") }
    }

    /// Every caption a page can show at once, with everything on.
    @Test func aPageHasAtMost120CaptionWords() {
        let local = AIInUse.named(.localServer), there = Self.there
        let pages: [String: [String]] = [
            "General": [SettingsText.userName, SettingsText.microphone, SettingsText.outputFolder, SettingsText.updates],
            "Meetings": [SettingsText.offerCalls, SettingsText.calendar(summaryAI: local),
                         SettingsText.checkThat(on: true, background: true, contextFile: true),
                         SettingsText.prepareAtStart(contextFile: true), SettingsText.backgroundTranscription,
                         SettingsText.transcribeEveryMeeting(summaryAI: local, localServer: there), SettingsText.language,
                         SettingsText.modelNotDownloaded],
            "Summaries": [SettingsText.summaryModel(local), SettingsText.personalContext(summaryAI: local),
                          SettingsText.peopleFiles, SettingsText.covers(engine: .openRouter, summaryAI: local),
                          SettingsText.coverEngine(.openRouter), SettingsText.randomLook,
                          SettingsText.coverEngineState(.localServer, .unavailable(reason: "No server at http://localhost:11434"))],
            "Dictation": [SettingsText.dictation(ai: local, localServer: there), SettingsText.accessibility,
                          SettingsText.shortcutSilent, SettingsText.fnKey, SettingsText.shortDictations,
                          SettingsText.textAround(ai: local)],
            "AI and Keys": [SettingsText.elevenLabsKey, SettingsText.openRouterKey, SettingsText.keys, SettingsText.aiApps,
                            SettingsText.usage],
            "Automations": [SettingsText.automations, SettingsText.note, SettingsText.reminders(everyone: false),
                            SettingsText.prompt(summaryAI: local), SettingsText.agent, SettingsText.webhook(transcript: true),
                            SettingsText.command],
            "Permissions": [SettingsText.microphoneAccess, SettingsText.callAudio, SettingsText.callAudioState, SettingsText.callDetectionFailed("-50"),
                            SettingsText.accessibility, SettingsText.shortcutSilent, SettingsText.screenRecording,
                            SettingsText.calendar(summaryAI: local), SettingsText.remindersAccess],
        ]
        for (page, texts) in pages {
            let count = texts.reduce(0) { $0 + words($1) }
            #expect(count <= 120, "\(page): \(count)")
        }
    }

    @Test func removingSaysHowManyMeetings() {
        #expect(SettingsText.removeTranscripts(1) == SettingsText.removeTranscript)
        #expect(SettingsText.removeTranscripts(3) == "Remove the transcripts and summaries of 3 meetings? The audio stays.")
    }

    @Test func whichAIIsInUse() {
        let codex = ProviderFactory.Selection(provider: .codex, model: "m", fellThroughFrom: nil)
        #expect(AIInUse(nil, pick: nil, for: .summary) == .unnamed)
        #expect(AIInUse(nil, pick: .codex, for: .dictation) == .unnamed)
        #expect(AIInUse(.success(codex), pick: .appleOnDevice, for: .summary) == .named(.codex))
        #expect(AIInUse(.failure(.noProvider), pick: nil, for: .summary) == .notSetUp)
        #expect(AIInUse(.failure(.noProvider), pick: .openRouter, for: .summary) == .named(.openRouter))   // no key yet
        #expect(AIInUse(.failure(.noProvider), pick: .appleOnDevice, for: .summary) == .notSetUp)          // can't summarize
        #expect(AIInUse(.failure(.noProvider), pick: .codex, for: .dictation) == .notSetUp)                // can't do dictation
        #expect(AIInUse(.failure(.backend("no models")), pick: .appleOnDevice, for: .summary) == .unnamed)
        #expect(AIInUse(.failure(.timedOut), pick: nil, for: .summary) == .unnamed)
        #expect(AIInUse(.failure(.timedOut), pick: .localServer, for: .summary) == .named(.localServer))
    }
}
