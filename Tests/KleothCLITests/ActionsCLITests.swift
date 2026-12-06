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
        settings.remindersEnabled = true
        settings.webhookEnabled = true
        #expect(run.actions(settings: settings) == [.webhook, .command])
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

    @Test func statusAndTestParse() throws {
        let status = try ActionsCommand.Status.parse(["--dir", "/tmp/Kleoth", "--failed", "--json"])
        #expect(status.meeting == nil && status.failed && status.json)
        #expect(status.library.root.path == "/tmp/Kleoth")
        let test = try ActionsCommand.Test.parse(["--command", "/usr/local/bin/invented", "--timeout", "10"])
        #expect(test.command == "/usr/local/bin/invented" && test.timeout == 10)
        #expect(Kleoth.configuration.subcommands.contains { $0 == ActionsCommand.self })
    }
}
