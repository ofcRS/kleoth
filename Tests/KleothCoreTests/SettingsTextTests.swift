import Foundation
import Testing
@testable import KleothCore

/// The short texts of Settings and the welcome window: their length, and that
/// each names who gets something and nobody else.
@Suite struct SettingsTextTests {
    static let summaryAIs: [AIInUse] = [
        .unnamed, .notSetUp, .named(.openRouter), .named(.localServer), .named(.claudeCode), .named(.codex),
    ]

    func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Every text that sends nothing. A text missing here is a text without a test.
    static var captions: [String] {
        [SettingsText.dictationShortcut, SettingsText.shortDictations, SettingsText.accessibility, SettingsText.shortcutSilent,
         SettingsText.fnKey, SettingsText.keptSound, SettingsText.shortcutTaken, SettingsText.agentMachine,
         SettingsText.agentMachineShared, SettingsText.worksOffline, SettingsText.waiting, SettingsText.cloudKeyMissing,
         SettingsText.openRouterKeyMissing, SettingsText.noAISetUp, SettingsText.receiverChanged(.named(.claudeCode)),
         SettingsText.webhookAddress, SettingsText.webhookSecret, SettingsText.promptTurnOn, SettingsText.noteFolder,
         SettingsText.commandFile, SettingsText.onDeviceModel, SettingsText.language, SettingsText.coversOff,
         SettingsText.randomLook, SettingsText.peopleFiles, SettingsText.previewEmpty, SettingsText.previewSample,
         SettingsText.keys, SettingsText.usage, SettingsText.usageWithoutKey, SettingsText.outputFolder,
         SettingsText.microphone, SettingsText.updates, SettingsText.screenRecording, SettingsText.screenRecordingNotAllowed,
         SettingsText.temporaryCopy, SettingsText.noTool, SettingsText.askInNewSession, SettingsText.pasteJSON,
         SettingsText.noMeetings]
            + CoverEngine.allCases.map(SettingsText.coverEngine)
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
                            "your AI", "your agent", "your URL", "iCloud"]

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
            (SettingsText.tryAgainCloud, ["ElevenLabs"]),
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
        }
        for ai in summaryAIs {
            let one = Set([receiver(ai)].compactMap { $0 })
            rows.append((SettingsText.summaryModel(ai), one))
            rows.append((SettingsText.coverRating(summaryAI: ai), one))
            rows.append((SettingsText.calendarCard(summaryAI: ai), one))
            rows.append((SettingsText.welcomeCalendar(summaryAI: ai), one))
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
            == "The transcript goes to Codex for the summary. Dictation cleanup has no AI yet: see Settings → Accounts.")
        #expect(line(.named(.codex), .named(.openRouter))
            == "The transcript goes to Codex for the summary, your dictated words and the text around the cursor to OpenRouter for cleanup. Change it in Settings → Accounts.")
        #expect(line(.named(.claudeCode), .named(.claudeCode))
            == "Claude Code gets the transcript for the summary, and your dictated words and the text around the cursor for cleanup. Change it in Settings → Accounts.")
        #expect(line(.named(.claudeCode), .named(.claudeCode), readsField: false)
            == "Claude Code gets the transcript for the summary, and your dictated words for cleanup. Change it in Settings → Accounts.")
        // These never get the text around the cursor.
        #expect(line(.notSetUp, .named(.appleOnDevice))
            == "Apple's on-device AI gets your dictated words for cleanup. Summaries have no AI yet: see Settings → Accounts.")
        #expect(line(.named(.localServer), .named(.localServer))
            == "Your local server gets the transcript for the summary, and your dictated words for cleanup. Change it in Settings → Accounts.")
        #expect(line(.notSetUp, .notSetUp).contains("need an AI"))
        for summary in [AIInUse.unnamed, .notSetUp, .named(.localServer)] {
            for dictation in [AIInUse.unnamed, .notSetUp, .named(.openRouter)] {
                #expect(line(summary, dictation).split(separator: " ").count <= 30)
            }
        }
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
        #expect(SettingsText.reminders(everyone: true).contains("everyone's tasks"))
        #expect(SettingsText.reminders(everyone: false).contains("your tasks and those without an owner"))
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
