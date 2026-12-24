import Foundation
import Testing
@testable import KleothCore

/// The texts of a meeting's page: each names who gets something and nobody else.
@Suite struct MeetingTextTests {
    static let here = SettingsTextTests.here, there = SettingsTextTests.there
    static let receivers = ["ElevenLabs", "OpenRouter", "local server", "Claude Code", "Codex", "your AI"]

    private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    @Test func whoGetsTheTranscript() {
        func goes(_ ai: AIInUse, _ server: URL = Self.here, context: Bool = false, spellings: Bool = false) -> String? {
            MeetingText.summaryGoes(to: ai, localServer: server, personalContext: context, spellings: spellings)
        }
        #expect(goes(.named(.codex)) == "The transcript, title and people's names go to Codex.")
        #expect(goes(.named(.localServer), Self.there, context: true)
            == "The transcript, title, people's names and personal context go to your local server.")
        #expect(goes(.named(.codex), spellings: true) == "The transcript, title, people's names and your spellings go to Codex.")
        #expect(goes(.named(.codex), context: true, spellings: true)
            == "The transcript, title, people's names, your spellings and personal context go to Codex.")
        #expect(goes(.unnamed) == "The transcript, title and people's names go to your AI.")
        for ai in [AIInUse.notSetUp, .named(.localServer), .named(.appleOnDevice)] {
            #expect(goes(ai, context: true, spellings: true) == nil)
        }
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var ai: AIInUse, server: URL, context: Bool, spellings: Bool, obstacle: String?, cloud: MeetingText.CloudLine?, runs: [AfterSummaryStep]
        var testDescription: String {
            "\(ai) \(server.host ?? "") context \(context) spellings \(spellings) obstacle \(obstacle ?? "-") \(String(describing: cloud)) \(runs)"
        }
        var summarizes: Bool { obstacle == nil }
        /// The one that gets the transcript.
        var receiver: String? {
            guard summarizes, !ai.isOnThisMac(localServer: server) else { return nil }
            return ai.name?.replacingOccurrences(of: "your local server", with: "local server")
        }
        var drawer: String? {
            guard summarizes, case .cover(let engine)? = runs.first else { return nil }
            return engine == .localServer ? "local server" : engine.displayName
        }
        var isCloud: Bool { cloud == .offered(hasKey: true) || cloud == .again }
        var lines: [String] {
            MeetingText.newSummary(ai: ai, localServer: server, personalContext: context, spellings: spellings, obstacle: obstacle,
                                   cloud: cloud, runs: runs)
        }
    }

    static let cases: [Case] = {
        let all = AfterMeetingAction.runOrder.map(AfterSummaryStep.action)
        let runs = [[], [.action(.webhook)], all] + CoverEngine.allCases.map { [.cover($0)] + all }
        var cases: [Case] = []
        for ai in SettingsTextTests.summaryAIs + [.named(.appleOnDevice)] {
            for server in [here, there] {
                for (context, spellings) in [(false, false), (true, false), (false, true), (true, true)] {
                    for obstacle in [nil, SettingsText.noAISetUp] where ai != .notSetUp || obstacle != nil {
                        for cloud in [nil, .offered(hasKey: true), .offered(hasKey: false), .again] as [MeetingText.CloudLine?] {
                            for runs in runs {
                                cases.append(Case(ai: ai, server: server, context: context, spellings: spellings, obstacle: obstacle,
                                                  cloud: cloud, runs: runs))
                            }
                        }
                    }
                }
            }
        }
        return cases
    }()

    /// A receiver is named exactly when it gets something.
    @Test func newSummaryNamesWhoGetsWhat() {
        for each in Self.cases {
            let text = each.lines.joined(separator: " ")
            var expected = Set([each.receiver, each.drawer].compactMap { $0 })
            // The missing key's line names ElevenLabs as well: as the one the key is for.
            if each.cloud != nil { expected.insert("ElevenLabs") }
            #expect(Set(Self.receivers.filter { text.contains($0) }) == expected, "\(each): \(text)")
            #expect(text.contains("the sound") == each.isCloud, "\(each)")
            #expect(text.contains("sound and your spellings") == (each.isCloud && each.spellings), "\(each): \(text)")
            #expect(text.contains("names and your spellings go") == (each.spellings && !each.context && each.receiver != nil), "\(each): \(text)")
            // "Also": beside a transcript that is sent, and only then.
            #expect(text.contains("also") == (each.cloud == .offered(hasKey: true) && each.receiver != nil), "\(each): \(text)")
            #expect(each.lines.contains(SettingsText.cloudKeyMissing) == (each.cloud == .offered(hasKey: false)), "\(each)")
            #expect(text.contains("personal context") == (each.context && each.receiver != nil), "\(each): \(text)")
            #expect(text.contains("on this Mac") == (each.summarizes && each.ai.isOnThisMac(localServer: each.server)), "\(each)")
            #expect(text.contains("Then runs") == (each.summarizes && !each.runs.isEmpty), "\(each)")
            // Another AI than the one that draws writes the scene.
            #expect(text.contains("gets the text for its scene") == (each.drawer != nil && each.receiver != nil && each.receiver != each.drawer),
                    "\(each): \(text)")
            if let obstacle = each.obstacle { #expect(each.lines.last == obstacle) }
            for line in each.lines { #expect(words(line) <= 30, "\(line)") }
        }
    }

    @Test func newSummaryInFull() {
        func lines(_ ai: AIInUse, spellings: Bool = false, _ cloud: MeetingText.CloudLine?, _ runs: [AfterSummaryStep] = []) -> [String] {
            MeetingText.newSummary(ai: ai, localServer: Self.here, personalContext: false, spellings: spellings, obstacle: nil, cloud: cloud, runs: runs)
        }
        #expect(lines(.named(.codex), .offered(hasKey: true), [.cover(.codex), .action(.webhook), .action(.agent)]) == [
            "Fully Transcribe in the Cloud also sends the sound to ElevenLabs.",
            "The transcript, title and people's names go to Codex.",
            "Then runs: Cover by Codex, Webhook, Your agent.",
        ])
        #expect(lines(.named(.claudeCode), .offered(hasKey: true), [.cover(.codex), .action(.webhook)]).last
            == "Then runs: Cover by Codex (Claude Code gets the text for its scene), Webhook.")
        // The text for the scene stays here.
        #expect(lines(.named(.localServer), nil, [.cover(.codex)]) == ["The summary is written on this Mac.", "Then runs: Cover by Codex."])
        #expect(lines(.named(.localServer), spellings: true, .offered(hasKey: true)) == [
            "Fully Transcribe in the Cloud sends the sound and your spellings to ElevenLabs.", "The summary is written on this Mac."])
        #expect(lines(.named(.codex), .again) == ["Sends the sound to ElevenLabs again.", "The transcript, title and people's names go to Codex."])
        #expect(lines(.named(.codex), spellings: true, .again).first == "Sends the sound and your spellings to ElevenLabs again.")
        // Never a line that promises a summary nobody can write.
        #expect(lines(.notSetUp, nil, [.action(.webhook)]) == ["No AI is set up."])
        #expect(lines(.notSetUp, .offered(hasKey: true)) == ["Fully Transcribe in the Cloud sends the sound to ElevenLabs.", "No AI is set up."])
    }

    /// A menu is as wide as its longest line.
    @Test func menuLinesAreSplit() {
        let runs = "Then runs: Cover by your local server, Notes folder, Reminders, Webhook, Your agent, Your prompt, Command."
        let short = "The transcript, title, people's names and personal context go to your local server."
        #expect(MeetingText.menuLines([short, runs]) == [
            short, "Then runs: Cover by your local server, Notes folder, Reminders, Webhook,", "Your agent, Your prompt, Command."])
        let long = Array(repeating: "lighthouse", count: 20).joined(separator: " ")
        let split = MeetingText.menuLines([long])
        #expect(split.count == 3 && split.allSatisfy { $0.count <= 84 } && split.joined(separator: " ") == long)
        // Sentence by sentence first.
        #expect(MeetingText.menuLines([SettingsText.covers(engine: .openRouter, summaryAI: .named(.codex))]) == [
            "Codex gets the title, summary, tasks, other covers and your comments.",
            "OpenRouter gets the scene, with product, project and company names.",
            "Only participants' names are taken out."])
        let unbroken = String(repeating: "x", count: 200)
        #expect(MeetingText.menuLines([unbroken]) == [unbroken])
    }

    @Test func remindersAdded() {
        #expect(MeetingText.remindersAdded(2, alreadyThere: 0, list: "Kleoth") == "Added 2 to \"Kleoth\".")
        #expect(MeetingText.remindersAdded(1, alreadyThere: 2, list: "Kleoth") == "Added 1 to \"Kleoth\", 2 were already there.")
        #expect(MeetingText.remindersAdded(2, alreadyThere: 1, list: "Kleoth") == "Added 2 to \"Kleoth\", 1 was already there.")
        #expect(MeetingText.remindersAdded(0, alreadyThere: 1, list: "Yard") == "Already in \"Yard\".")
        #expect(MeetingText.remindersBusy(isReminders: true) == "Reminders is busy. Try again.")
        #expect(MeetingText.remindersBusy(isReminders: false) == "Another automation runs for this meeting. Try again soon.")
        #expect(MeetingText.remindersFailed("The list is gone.") == "Not added: The list is gone.")
    }

    @Test func tasksAndCovers() {
        #expect(MeetingText.openTasks(4) == "4 open" && MeetingText.openTasks(0) == "All done")
        #expect(MeetingText.tickNotSaved("The disk is full.") == "The tick wasn't saved: The disk is full.")
        #expect(MeetingText.playFrom(245) == "Play from 4:05")
        #expect(MeetingText.coverDrawing(hasPicture: false) == "Drawing a cover…" && MeetingText.coverDrawing(hasPicture: true) == "Drawing a new cover…")
        #expect(MeetingText.coverFailed("Codex timed out.", hasPicture: false) == "No cover: Codex timed out.")
        #expect(MeetingText.coverFailed("Codex timed out.", hasPicture: true) == "No new cover: Codex timed out.")
        // What `CoverController` keeps starts with words of its own.
        #expect(MeetingText.coverFailed(CoverDrawing.message(for: CoverError.noImage, engine: .codex), hasPicture: false)
            == "No cover: Codex didn't draw an image")
    }

    @Test func theBarsButtonSaysWhereItGoes() {
        #expect(MeetingText.backToTitle == "Back to the title")
    }

    @Test func whyATitleStays() {
        #expect(MeetingText.renameWhileBusy == "This meeting is being worked on. Rename it when that is done.")
        #expect(MeetingText.notRenamed("The disk is full.") == "Not renamed: The disk is full.")
        #expect(words(MeetingText.renameWhileBusy) <= 14)
    }

    @Test func whoWroteAndDrew() {
        #expect(MeetingText.writtenBy(provider: "codex", model: "gpt-9") == "Written by Codex, gpt-9")
        #expect(MeetingText.writtenBy(provider: "local", model: " ") == "Written by your local server")
        // Meetings from before there was a choice: OpenRouter, when a model is named.
        #expect(MeetingText.writtenBy(provider: nil, model: "z-ai/glm") == "Written by OpenRouter, z-ai/glm")
        #expect(MeetingText.writtenBy(provider: nil, model: nil) == nil)
        #expect(MeetingText.writtenBy(provider: "tomorrow", model: "m") == "Written by m")
        #expect(MeetingText.drawnBy(engine: "codex", look: "film-poster") == "Film poster, drawn by Codex")
        #expect(MeetingText.drawnBy(engine: "local", look: "clay") == "Drawn by your local server")
        #expect(MeetingText.drawnBy(engine: "tomorrow", look: "one-story") == CoverStyle.oneStory.displayName)
        #expect(MeetingText.drawnBy(engine: nil, look: nil) == nil)
    }

    @Test func addingOneTaskSaysWhatGoesWhere() {
        for part in ["this task", "owner and due date", "meeting's title, date and link", "iCloud"] {
            #expect(MeetingText.addOneToReminders.contains(part))
        }
        #expect(words(MeetingText.addOneToReminders) <= 30)
        for line in [MeetingText.notTranscribed, MeetingText.noSound, MeetingText.noSummary, MeetingText.ticksUnreadable,
                     MeetingText.remindersNotAllowed, MeetingText.coverSkipped, MeetingText.summaryUnreadable,
                     MeetingText.transcriptUnreadable, MeetingText.noWords] {
            #expect(words(line) <= 14 && line.hasSuffix("."), "\(line)")
            #expect(Self.receivers.allSatisfy { !line.contains($0) }, "\(line)")
        }
    }
}
