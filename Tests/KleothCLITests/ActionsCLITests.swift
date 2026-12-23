import Foundation
import Testing
import KleothCore
@testable import kleoth

/// `kleoth actions`: what each command line parses to and which actions a
/// run picks. No real meeting is read and no real script is run.
@Suite struct ActionsCLITests {
    @Test func runParsesItsOverrides() throws {
        let run = try ActionsCommand.Run.parse(["2026-01-01", "--action", "notes", "command", "--command", "~/bin/invented-hook",
                                                "--timeout", "30", "--notes-folder", "/tmp/Invented Vault"])
        #expect(run.meeting == "2026-01-01")
        let settings = run.settings(base: AfterMeetingSettings())
        #expect(settings.commandURL?.path == NSHomeDirectory() + "/bin/invented-hook")
        #expect(settings.commandTimeoutSeconds == 30)
        #expect(settings.notesFolder == "/tmp/Invented Vault")
        #expect(run.actions(settings: settings) == [.notes, .command])
    }

    @Test func runRefusesRemindersAndUnknownActions() {
        #expect(throws: Error.self) { try ActionsCommand.Run.parse(["x", "--action", "reminders"]) }
        #expect(throws: Error.self) { try ActionsCommand.Run.parse(["x", "--action", "slack"]) }
        #expect(throws: Error.self) { try ActionsCommand.Run.parse(["x", "--timeout", "2"]) }
        #expect(throws: Error.self) { try ActionsCommand.Run.parse([]) }
    }

    @Test func withoutActionRunsWhatIsOnExceptReminders() throws {
        let run = try ActionsCommand.Run.parse(["x"])
        var settings = AfterMeetingSettings()
        #expect(run.actions(settings: settings).isEmpty)
        settings.commandEnabled = true
        settings.commandPath = "/usr/local/bin/invented-hook"
        settings.remindersEnabled = true
        settings.webhookEnabled = true
        settings.webhookURL = "https://hooks.example.test/k"
        #expect(run.actions(settings: settings) == [.webhook, .command])
    }

    /// No half-on switches (design 2026-12-08 §2): an action that is on
    /// without its value is skipped, never recorded as failed; naming it is
    /// refused before anything is written, saying which key to set.
    @Test func anActionWithoutItsValueIsSkippedAndNamingItIsRefused() throws {
        let run = try ActionsCommand.Run.parse(["x"])
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true                        // no folder
        settings.webhookEnabled = true
        settings.webhookURL = "https://hooks.example.test/k"
        #expect(run.actions(settings: settings) == [.webhook])
        #expect(run.unready(settings: settings).isEmpty)    // not named: skipped, said in `skipped`
        #expect(run.skipped(settings: settings) == ["Notes folder is on but needs a folder (after_meeting_notes_folder)."])

        let named = try ActionsCommand.Run.parse(["x", "--action", "notes", "webhook"])
        let lines = named.unready(settings: settings)
        #expect(lines == ["Notes folder needs a folder: set after_meeting_notes_folder in config.json or pass --notes-folder."])
        let fixed = try ActionsCommand.Run.parse(["x", "--action", "notes", "--notes-folder", "/tmp/Invented Vault"])
        #expect(fixed.unready(settings: fixed.settings(base: settings)).isEmpty)
    }

    /// "Your prompt" runs from the command line too (design 2026-12-08 §4).
    @Test func thePromptIsAnActionByName() throws {
        let run = try ActionsCommand.Run.parse(["x", "--action", "prompt"])
        var settings = AfterMeetingSettings()
        #expect(run.unready(settings: settings) == ["Your prompt needs a prompt: set after_meeting_prompt_text in config.json."])
        settings.promptText = "List the invented decisions."
        #expect(run.unready(settings: settings).isEmpty)
        #expect(run.actions(settings: settings) == [.prompt])
    }

    /// "Your agent" needs Check that's connection from config.json (design 2026-12-08 §5).
    @Test func theAgentNeedsCheckThatsConnection() throws {
        let run = try ActionsCommand.Run.parse(["x", "--action", "agent"])
        var settings = AfterMeetingSettings()
        settings.agentEnabled = true
        #expect(run.unready(settings: settings) == [
            "Your agent needs an SSH host (Check that's): set live_check_host and live_check_project (or after_meeting_agent_thread) in config.json.",
        ])
        var connection = LiveCheckSettings()
        connection.host = "devbox.invented"
        connection.project = "11111111-2222-3333-4444-555555555555"
        #expect(run.unready(settings: settings, liveCheck: connection).isEmpty)
        // Without --action, an agent on and set up runs with the others.
        let all = try ActionsCommand.Run.parse(["x"])
        #expect(all.actions(settings: settings, liveCheck: connection) == [.agent])
        #expect(all.actions(settings: settings).isEmpty)
    }

    /// A run from the command line leaves no retry for the app to pick up
    /// later with ITS settings: a "later" is recorded as failed, to be run
    /// again by hand, and the exit status still says 75. Invented script,
    /// invented sample meeting in a temporary folder.
    @Test func aRetryFromTheCommandLineIsLeftToTheUser() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try AfterMeetingSample.write(in: parent)
        let hook = parent.appendingPathComponent("invented-hook")
        try Data("#!/bin/sh\necho 'the invented host is asleep' >&2\nexit 75\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        var settings = AfterMeetingSettings()
        settings.commandPath = hook.path

        let run = try ActionsCommand.Run.parse(["x", "--action", "command"])
        let status = try await run.perform([.command], in: dir, engine: AfterMeetingEngine(settings: settings))
        #expect(status == 75)
        let entry = try #require(AfterMeetingStore().load(in: dir)[.command])
        #expect(entry.state == .failed)
        #expect(entry.nextAttemptAt == nil)
        #expect(entry.lastError?.contains("the invented host is asleep") == true)
        #expect(entry.lastError?.contains("run it again by hand") == true)
    }

    /// Nothing runs, nothing is recorded: the summary is from an earlier transcript.
    @Test func anOutdatedSummaryExits75AndRecordsNothing() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try AfterMeetingSample.write(in: parent)
        try MeetingStatusStore().setOutdatedSummary(true, in: dir)
        var settings = AfterMeetingSettings()
        settings.commandPath = "/usr/bin/true"

        let run = try ActionsCommand.Run.parse(["x", "--action", "command"])
        let status = try await run.perform([.command], in: dir, engine: AfterMeetingEngine(settings: settings))
        #expect(status == 75)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("actions.json").path))
    }

    @Test func statusAndTestParse() throws {
        let status = try ActionsCommand.Status.parse(["--dir", "/tmp/Kleoth", "--failed", "--json"])
        #expect(status.meeting == nil && status.failed && status.json)
        #expect(status.library.root.path == "/tmp/Kleoth")
        let test = try ActionsCommand.Test.parse(["--command", "/usr/local/bin/invented", "--timeout", "10"])
        #expect(test.command == "/usr/local/bin/invented" && test.timeout == 10)
        #expect(Kleoth.configuration.subcommands.contains { $0 == ActionsCommand.self })
    }
}
