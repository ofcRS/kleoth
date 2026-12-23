import Foundation
import Testing
@testable import KleothCore

/// No half-on switches (design 2026-12-08 §2): an action that is on but lacks
/// what it needs runs as if off — no entry, no failure, no mark — and the
/// failures older versions recorded for it stop showing as failures.
@Suite struct AfterMeetingReadinessTests {
    typealias Clock = AfterMeetingEngineTests.Clock

    @Test func everyActionIsOffUntilItsSwitchIsOn() {
        let setup = AfterMeetingSetup(settings: AfterMeetingSettings(), remindersAccess: true)
        for action in AfterMeetingAction.allCases {
            #expect(setup.readiness(action) == .off, "\(action)")
        }
        #expect(setup.readyActions.isEmpty)
    }

    @Test func aSwitchWithoutItsValueIsNotReady() {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.webhookEnabled = true
        settings.commandEnabled = true
        settings.remindersEnabled = true
        let setup = AfterMeetingSetup(settings: settings, remindersAccess: false)
        #expect(setup.readiness(.notes) == .needs("Needs a folder"))
        #expect(setup.readiness(.webhook) == .needs("Needs a webhook URL"))
        #expect(setup.readiness(.command) == .needs("Needs a program"))
        #expect(setup.readiness(.reminders) == .needs("Needs access to Reminders"))
        #expect(setup.readyActions.isEmpty)
        // A cleared field in the app (a single space) is no value either.
        settings.notesFolder = AfterMeetingSettings.clearedValue
        #expect(AfterMeetingSetup(settings: settings).readiness(.notes) == .needs("Needs a folder"))
    }

    @Test func aValueThatCanNeverWorkIsNotReadyEither() {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = "Invented Vault"                    // not a full path
        settings.webhookEnabled = true
        settings.webhookURL = "http://hooks.example.test/k"        // plain http to another machine
        settings.commandEnabled = true
        settings.commandPath = "bin/invented-hook"                 // not a full path
        let setup = AfterMeetingSetup(settings: settings)
        #expect(setup.readiness(.notes) == .needs("Needs a full folder path"))
        #expect(setup.readiness(.webhook) == .needs("Needs an https:// URL"))
        #expect(setup.readiness(.command) == .needs("Needs a full path to the program"))
        settings.webhookURL = "not a url"
        #expect(AfterMeetingSetup(settings: settings).readiness(.webhook) == .needs("Needs a webhook URL"))
    }

    /// Review §14 item 7: a program that is there but can never run (not
    /// executable, a folder) is not ready, instead of failing every meeting.
    /// One that is gone (a volume not mounted) still fails when it runs.
    @Test func aProgramThatCannotRunIsNotReady() throws {
        let folder = try AfterMeetingFixture.temporaryFolder("readiness")
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("invented-hook.sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = script.path
        #expect(AfterMeetingSetup(settings: settings).readiness(.command) == .needs("Needs a program that can run"))
        settings.commandPath = folder.path
        #expect(AfterMeetingSetup(settings: settings).readiness(.command) == .needs("Needs a program that can run"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        settings.commandPath = script.path
        #expect(AfterMeetingSetup(settings: settings).readiness(.command) == .ready)
        settings.commandPath = folder.appendingPathComponent("gone.sh").path
        #expect(AfterMeetingSetup(settings: settings).readiness(.command) == .ready)
    }

    @Test func readyActionsAreThoseWithEverythingTheyNeedInRunOrder() {
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = "~/bin/invented-hook"                // checked on disk only when it runs
        settings.notesEnabled = true
        settings.notesFolder = "/tmp/Invented Vault"
        settings.webhookEnabled = true
        settings.webhookURL = "http://localhost:8080/k"
        settings.remindersEnabled = true
        #expect(AfterMeetingSetup(settings: settings, remindersAccess: true).readyActions
                == [.notes, .reminders, .webhook, .command])
        #expect(AfterMeetingSetup(settings: settings, remindersAccess: false).readyActions == [.notes, .webhook, .command])
        // What a named action needs, whatever its switch says (the CLI's --action).
        settings.notesEnabled = false
        #expect(AfterMeetingSetup(settings: settings).missing(.notes) == nil)
        settings.notesFolder = ""
        #expect(AfterMeetingSetup(settings: settings).missing(.notes) == "Needs a folder")
    }

    /// Every "not set" line versions up to this one recorded, and nothing else.
    @Test func theOldNotSetFailuresAreRecognised() {
        let setupLines = [
            "No notes folder is set: choose one in Settings → After a Meeting.",
            "The notes folder must be a full path (Invented Vault).",
            "No webhook URL is set: enter one in Settings → After a Meeting.",
            "The webhook URL isn't a URL.",
            "The webhook URL must start with https:// (http:// only to this Mac: localhost).",
            "No command is set: choose one in Settings → After a Meeting.",
            "The command must be a full path (bin/invented-hook).",
            "Kleoth has no access to Reminders: allow it in System Settings → Privacy & Security → Reminders.",
            // With the page's name now.
            "No notes folder is set: choose one in Settings → Automations.",
            "No webhook URL is set: enter one in Settings → Automations.",
            "No command is set: choose one in Settings → Automations.",
        ]
        for line in setupLines {
            #expect(AfterMeetingSetup.isSetupFailure(line), "\(line)")
        }
        let realFailures = [
            "Exit 1: invented failure", "HTTP 404", "There is no file at /tmp/invented-hook.",
            "/tmp/invented-hook is not executable (chmod +x it).", "The notes folder isn't there: /tmp/Invented Vault",
            "The Reminders list picked in Settings is gone: pick another.", "",
        ]
        for line in realFailures {
            #expect(!AfterMeetingSetup.isSetupFailure(line), "\(line)")
        }
        #expect(!AfterMeetingSetup.isSetupFailure(nil))
    }

    @Test func aMissingValueNamesThePageThatHasIt() {
        #expect(AfterMeetingSettings().notesFolderProblem == "No notes folder is set: choose one in Settings → Automations.")
        #expect(AfterMeetingWebhook.problem(with: "") == "No webhook URL is set: enter one in Settings → Automations.")
        #expect(AfterMeetingCommand.problem(path: " ") == "No command is set: choose one in Settings → Automations.")
        #expect(AfterMeetingCommand.problem(with: nil) == "No command is set: choose one in Settings → Automations.")
        #expect(AfterMeetingPrompt.PromptTooLong(budget: 10).description.hasSuffix("shorten it in Settings → Automations."))
    }

    @Test func anOldNotSetFailureIsNoFailureAndNeverRan() {
        let now = AfterMeetingFixture.start
        var record = AfterMeetingRecord()
        record[.notes] = AfterMeetingEntry(
            state: .failed, trigger: .automatic, attempts: 1, queuedAt: now, finishedAt: now,
            lastError: "No notes folder is set: choose one in Settings → After a Meeting.")
        record[.command] = AfterMeetingEntry(
            state: .failed, trigger: .automatic, attempts: 1, queuedAt: now, finishedAt: now, lastError: "Exit 1")
        #expect(record.failedActions == [.command])
        #expect(record.failedActions(among: [.notes, .command]) == [.command])
        #expect(record[.notes]?.isSetupFailure == true)
        #expect(record.shown(.notes) == nil)                       // the page shows it as never run
        #expect(record.shown(.command)?.state == .failed)
        #expect(!record.hasRun(.notes))
        #expect(record.hasRun(.command))
        // Once its folder is set, the next summary the app writes runs it.
        #expect(AfterMeetingPlan.automatic(enabled: [.notes, .command], record: record) == [.notes])
        // Settings' last result is the last one that did something.
        let items = [AfterMeetingScan.Item(directory: URL(fileURLWithPath: "/tmp/kleoth-invented/m"), record: record)]
        #expect(AfterMeetingScan.lastResults(items)[.notes] == nil)
        #expect(AfterMeetingScan.lastResults(items)[.command] != nil)
    }

    /// Check that on without a host, a project or a Scribe key holds no
    /// hotkey and says nothing during a meeting: it is off until it has them.
    @Test func checkThatIsReadyOnlyWithEverythingAPressNeeds() {
        var live = LiveCheckSettings()
        #expect(live.readiness(hasScribeKey: true) == .off)
        live.enabled = true
        #expect(live.readiness(hasScribeKey: true) == .needs("Needs an SSH host and a T3 project"))
        live.host = "devbox.invented"
        #expect(live.readiness(hasScribeKey: true) == .needs("Needs a T3 project"))
        live.host = ""
        live.project = "invented-project"
        #expect(live.readiness(hasScribeKey: true) == .needs("Needs an SSH host"))
        live.host = "devbox.invented"
        #expect(live.readiness(hasScribeKey: false) == .needs("Needs an ElevenLabs key"))
        #expect(live.readiness(hasScribeKey: true) == .ready)
        live.provider = "codex"                                     // without its model
        #expect(live.readiness(hasScribeKey: true).hint?.hasPrefix("Needs") == true)
        #expect(!live.readiness(hasScribeKey: true).isReady)
        live.provider = ""
        live.host = "-oProxyCommand=invented"                       // refused by the validation
        #expect(!live.readiness(hasScribeKey: true).isReady)
    }

    /// The app's worker asks for the actions that are READY: a pending round
    /// of an action that lost its value meanwhile waits, like one switched off.
    @Test func aPendingRoundOfAnActionThatLostItsValueWaits() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let clock = Clock()
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = library.root.path
        let engine = AfterMeetingEngine(settings: settings, now: { clock.now })
        try engine.begin(.notes, in: dir, trigger: .automatic)
        let record = AfterMeetingStore().load(in: dir)
        settings.notesFolder = ""
        let setup = AfterMeetingSetup(settings: settings)
        #expect(AfterMeetingPlan.due(record: record, enabled: setup.readyActions, now: clock.now).isEmpty)
        settings.notesFolder = library.root.path
        #expect(AfterMeetingPlan.due(record: record, enabled: AfterMeetingSetup(settings: settings).readyActions,
                                     now: clock.now).map(\.action) == [.notes])
    }

    /// Shown as missing an AI, and still run: one that is away for a moment
    /// must not skip the prompt silently.
    @Test func thePromptIsShownWithoutAnAIButStillRuns() {
        var settings = AfterMeetingSettings()
        settings.promptEnabled = true
        settings.promptText = "List the invented risks."
        settings.notesEnabled = true
        settings.notesFolder = "/tmp/invented-notes"
        let setup = AfterMeetingSetup(settings: settings)
        #expect(setup.shownReadiness(.prompt, hasAI: false) == .needs("Needs a working AI"))
        #expect(setup.shownReadiness(.prompt, hasAI: true) == .ready)
        #expect(setup.shownReadiness(.notes, hasAI: false) == .ready)
        #expect(setup.shownReadiness(.command, hasAI: false) == .off)
        #expect(setup.readyActions == [.notes, .prompt])
        #expect(setup.missing(.prompt) == nil)
    }

    /// Settings shows where a meeting goes, never what can hold a token.
    @Test func onlyTheWebhooksHostIsShown() {
        func host(_ url: String) -> String? { AfterMeetingSettings(webhookURL: url).webhookHost }
        #expect(host("https://user:pass@hooks.example.test/services/T0/invented?key=invented#x") == "hooks.example.test")
        #expect(host(" http://localhost:5678/hook ") == "localhost:5678")
        #expect(host("") == nil)
        #expect(host("invented-token") == nil)
    }
}
