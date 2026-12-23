import Foundation
import Testing
@testable import KleothCore

/// What a Settings sheet writes, and when it refuses.
@Suite struct SettingsDraftTests {
    @Test func onlyWhatWasChangedAndShownIsWritten() {
        var live = LiveCheckSettings(); live.host = "devbox"; live.project = "p-1"; live.contextFile = "~/notes.md"; live.windowSeconds = 90
        var after = AfterMeetingSettings(); after.agentThread = "t-1"
        let loaded = AgentDraft(.automation, liveCheck: live, afterMeeting: after)
        #expect(loaded.changes(since: loaded).isEmpty)
        var draft = loaded
        draft.host = " devbox2 "; draft.thread = ""
        #expect(draft.changes(since: loaded) == [
            .init(key: "live_check_host", value: "devbox2"), .init(key: "after_meeting_agent_thread", value: "")])
        draft.contextFile = "~/other.md"; draft.windowSeconds = 300      // not in this sheet
        #expect(draft.changes(since: loaded).count == 2)
    }

    @Test func aProblemKeepsTheSwitchOff() {
        var draft = AgentDraft(.checkThat, liveCheck: LiveCheckSettings(), afterMeeting: AfterMeetingSettings())
        #expect(draft.problem(turningOn: true) != nil)       // no host, no project
        #expect(draft.problem(turningOn: false) == nil)      // a cleared field shows config.json's value again
        draft.host = "dev box; rm"; draft.project = "p-1"
        #expect(draft.problem(turningOn: false) != nil)      // can never work
    }

    @Test func checkThatWritesItsOwnFieldsAndNotTheAutomations() {
        let loaded = AgentDraft(.checkThat, liveCheck: LiveCheckSettings(windowSeconds: 90, cardSeconds: 45),
                                afterMeeting: AfterMeetingSettings())
        #expect(loaded.changes(since: loaded).isEmpty)       // 90 s is no choice of the picker: kept
        var draft = loaded
        draft.host = "devbox"; draft.project = "p-1"; draft.provider = "claude"; draft.model = "m-1"
        draft.sshOptions = "-p 2222"; draft.contextFile = "~/notes.md\n"
        draft.windowSeconds = 300; draft.cardSeconds = 60
        draft.thread = "t-1"; draft.instructions = "Invented"
        #expect(draft.changes(since: loaded) == [
            .init(key: "live_check_host", value: "devbox"), .init(key: "live_check_project", value: "p-1"),
            .init(key: "live_check_provider", value: "claude"), .init(key: "live_check_model", value: "m-1"),
            .init(key: "live_check_ssh_options", value: "-p 2222"), .init(key: "live_check_context_file", value: "~/notes.md"),
            .init(key: "live_check_window_seconds", value: "300"), .init(key: "live_check_card_seconds", value: "60"),
        ])
    }

    @Test func aStraySpaceIsNoChange() {
        let loaded = PromptDraft(AfterMeetingSettings(promptText: "List the risks", promptName: "Risks"))
        var draft = loaded
        draft.text = "List the risks\n"; draft.name = " Risks"
        #expect(draft.changes(since: loaded).isEmpty)

        let stored = PromptDraft(AfterMeetingSettings(promptText: "List the risks\n"))
        #expect(stored.changes(since: stored).isEmpty)
    }

    /// What `load(config:)` reads back is what the sheet showed.
    @Test func everyChangeReadsBackAsItWasTyped() {
        let none = AfterMeetingSettings()
        var webhook = WebhookDraft(none)
        webhook.url = "https://hooks.example.test/a"; webhook.secret = "invented"; webhook.transcript = true
        var command = CommandDraft(none)
        command.path = "/usr/bin/true"; command.timeoutSeconds = 300
        var prompt = PromptDraft(none)
        prompt.name = "Risks"; prompt.text = "List the risks.\nOne per line."
        var agent = AgentDraft(.automation, liveCheck: LiveCheckSettings(), afterMeeting: none)
        agent.thread = "t-1"; agent.instructions = "File it."
        let changes = webhook.changes(since: .init(none)) + command.changes(since: .init(none))
            + prompt.changes(since: .init(none))
            + agent.changes(since: AgentDraft(.automation, liveCheck: LiveCheckSettings(), afterMeeting: none))
        let read = none.overlaid(with: Dictionary(uniqueKeysWithValues: changes.map { ($0.key, $0.value) }))
        #expect(changes.count == 9)
        #expect(WebhookDraft(read) == webhook)
        #expect(CommandDraft(read) == command)
        #expect(PromptDraft(read) == prompt)
        #expect(read.agentThread == "t-1")
        #expect(read.agentInstructions == "File it.")
        #expect(read.enabledActions.isEmpty)       // a draft never writes a switch
    }

    @Test func anAutomationWithAThreadNeedsNoProject() {
        var draft = AgentDraft(.automation, liveCheck: LiveCheckSettings(host: "devbox"), afterMeeting: AfterMeetingSettings())
        #expect(draft.problem(turningOn: true) == "Needs a T3 project or thread")
        draft.thread = "t-1"
        #expect(draft.problem(turningOn: true) == nil)
        draft.host = ""
        #expect(draft.problem(turningOn: true) == "Needs an SSH host")
        // Check that does not take the automation's thread.
        var check = AgentDraft(.checkThat, liveCheck: LiveCheckSettings(host: "devbox"), afterMeeting: AfterMeetingSettings())
        check.thread = "t-1"
        #expect(check.problem(turningOn: true) == "Needs a T3 project")
    }

    @Test(arguments: [AgentDraft.Place.checkThat, .automation])
    func whatCanNeverWorkIsRefusedAlsoWhenSaving(place: AgentDraft.Place) {
        let live = LiveCheckSettings(host: "devbox", project: "p-1", provider: "claude", model: "m-1")
        let good = AgentDraft(place, liveCheck: live, afterMeeting: AfterMeetingSettings())
        #expect(good.problem(turningOn: true) == nil)
        for change: (inout AgentDraft) -> Void in [
            { $0.host = "dev box" }, { $0.project = "p 1" }, { $0.provider = "cla'ude" }, { $0.model = "m 1" },
            { $0.sshOptions = "-i 'open" },
        ] {
            var draft = good
            change(&draft)
            #expect(draft.problem(turningOn: false) != nil)
        }
        var draft = good
        draft.thread = "t 1"                                  // shown in the automation's sheet only
        #expect((draft.problem(turningOn: false) != nil) == (place == .automation))
        // Half a model is an empty field: refused only when turning on.
        draft = good
        draft.model = ""
        #expect(draft.problem(turningOn: false) == nil)
        #expect(draft.problem(turningOn: true) != nil)
        // Spaces around a value are not part of it.
        draft = good
        draft.host = " devbox "
        #expect(draft.problem(turningOn: true) == nil)
    }

    @Test func aWebhookGoesOverHTTPS() {
        var draft = WebhookDraft(AfterMeetingSettings())
        #expect(draft.problem(turningOn: true) != nil)
        #expect(draft.problem(turningOn: false) == nil)
        draft.url = "http://hooks.example.test"
        #expect(draft.problem(turningOn: false) != nil)
        draft.url = "https://hooks.example.test"
        #expect(draft.problem(turningOn: true) == nil)
    }

    @Test func aCommandIsAProgramThatCanRun() {
        var draft = CommandDraft(AfterMeetingSettings())
        #expect(draft.problem(turningOn: true) != nil)
        #expect(draft.problem(turningOn: false) == nil)
        draft.path = "/usr/bin/invented-program"
        #expect(draft.problem(turningOn: false) != nil)
        draft.path = " /usr/bin/true "
        #expect(draft.problem(turningOn: true) == nil)
    }

    @Test func anEmptyPromptIsRefusedOnlyWhenTurningOn() {
        var draft = PromptDraft(AfterMeetingSettings())
        draft.text = " \n"
        #expect(draft.problem(turningOn: true) != nil)
        #expect(draft.problem(turningOn: false) == nil)
        draft.text = "List the risks"; draft.name = ""        // no name: the default one
        #expect(draft.problem(turningOn: true) == nil)
    }
}
