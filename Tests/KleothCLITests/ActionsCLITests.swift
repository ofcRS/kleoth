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

    @Test func statusAndTestParse() throws {
        let status = try ActionsCommand.Status.parse(["--dir", "/tmp/Kleoth", "--failed", "--json"])
        #expect(status.meeting == nil && status.failed && status.json)
        #expect(status.library.root.path == "/tmp/Kleoth")
        let test = try ActionsCommand.Test.parse(["--command", "/usr/local/bin/invented", "--timeout", "10"])
        #expect(test.command == "/usr/local/bin/invented" && test.timeout == 10)
        #expect(Kleoth.configuration.subcommands.contains { $0 == ActionsCommand.self })
    }
}
