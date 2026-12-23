import Foundation
import Testing
@testable import KleothCore

/// The texts of a meeting's page: each names who gets something and nobody else.
@Suite struct MeetingTextTests {
    static let here = SettingsTextTests.here, there = SettingsTextTests.there
    static let receivers = ["ElevenLabs", "OpenRouter", "local server", "Claude Code", "Codex", "your AI"]

    private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    @Test func whoGetsTheTranscript() {
        #expect(MeetingText.summaryGoes(to: .named(.codex), localServer: Self.here, personalContext: false)
            == "The transcript, title and people's names go to Codex.")
        #expect(MeetingText.summaryGoes(to: .named(.localServer), localServer: Self.there, personalContext: true)
            == "The transcript, title, people's names and personal context go to your local server.")
        #expect(MeetingText.summaryGoes(to: .unnamed, localServer: Self.here, personalContext: false)
            == "The transcript, title and people's names go to your AI.")
        for ai in [AIInUse.notSetUp, .named(.localServer), .named(.appleOnDevice)] {
            #expect(MeetingText.summaryGoes(to: ai, localServer: Self.here, personalContext: true) == nil)
        }
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var ai: AIInUse, server: URL, context: Bool, obstacle: String?, cloud: MeetingText.CloudLine?, runs: [String]
        var testDescription: String { "\(ai) \(server.host ?? "") context \(context) obstacle \(obstacle ?? "-") \(String(describing: cloud)) \(runs)" }
        /// The one that gets the transcript.
        var receiver: String? {
            guard obstacle == nil, !ai.isOnThisMac(localServer: server) else { return nil }
            return ai.name?.replacingOccurrences(of: "your local server", with: "local server")
        }
        var lines: [String] {
            MeetingText.newSummary(ai: ai, localServer: server, personalContext: context, obstacle: obstacle, cloud: cloud, runs: runs)
        }
    }

    static let cases: [Case] = {
        let all = ["Notes folder", "Reminders", "Webhook", "Your agent", "Your prompt", "Command"]
        var cases: [Case] = []
        for ai in SettingsTextTests.summaryAIs + [.named(.appleOnDevice)] {
            for server in [here, there] {
                for context in [false, true] {
                    for obstacle in [nil, SettingsText.noAISetUp] where ai != .notSetUp || obstacle != nil {
                        for cloud in [nil, .offered(hasKey: true), .offered(hasKey: false), .again] as [MeetingText.CloudLine?] {
                            for runs in [[], ["Webhook"], all] {
                                cases.append(Case(ai: ai, server: server, context: context, obstacle: obstacle, cloud: cloud, runs: runs))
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
            var expected = Set([each.receiver].compactMap { $0 })
            // The missing key's line names ElevenLabs as well: as the one the key is for.
            if each.cloud != nil { expected.insert("ElevenLabs") }
            #expect(Set(Self.receivers.filter { text.contains($0) }) == expected, "\(each): \(text)")
            #expect(text.contains("sound to ElevenLabs") == (each.cloud == .offered(hasKey: true) || each.cloud == .again), "\(each)")
            #expect(each.lines.contains(SettingsText.cloudKeyMissing) == (each.cloud == .offered(hasKey: false)), "\(each)")
            #expect(text.contains("personal context") == (each.context && each.receiver != nil), "\(each): \(text)")
            #expect(text.contains("on this Mac") == (each.obstacle == nil && each.ai.isOnThisMac(localServer: each.server)), "\(each)")
            #expect(text.contains("Then runs") == (each.obstacle == nil && !each.runs.isEmpty), "\(each)")
            if let obstacle = each.obstacle { #expect(each.lines.last == obstacle) }
            for line in each.lines { #expect(words(line) <= 16, "\(line)") }
        }
    }

    @Test func newSummaryInFull() {
        func lines(_ ai: AIInUse, obstacle: String? = nil, _ cloud: MeetingText.CloudLine?, _ runs: [String] = []) -> [String] {
            MeetingText.newSummary(ai: ai, localServer: Self.here, personalContext: false, obstacle: obstacle, cloud: cloud, runs: runs)
        }
        #expect(lines(.named(.codex), .offered(hasKey: true), ["Cover by Codex", "Webhook", "Your agent"]) == [
            "Fully Transcribe in the Cloud also sends the sound to ElevenLabs.",
            "The transcript, title and people's names go to Codex.",
            "Then runs: Cover by Codex, Webhook, Your agent.",
        ])
        #expect(lines(.named(.localServer), nil, ["Webhook"]) == ["The summary is written on this Mac.", "Then runs: Webhook."])
        #expect(lines(.named(.codex), .again) == ["Sends the sound to ElevenLabs again.", "The transcript, title and people's names go to Codex."])
        // Never a line that promises a summary nobody can write.
        #expect(lines(.notSetUp, nil, ["Webhook"]) == ["No AI is set up."])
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
