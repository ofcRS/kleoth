import Testing
@testable import KleothCore

/// What a Settings sheet writes, and when its button works.
@Suite struct SettingsSheetStateTests {
    private func agent(host: String = "", project: String = "", provider: String = "", turningOn: Bool) -> SettingsSheetState<AgentDraft> {
        var live = LiveCheckSettings()
        live.host = host; live.project = project; live.provider = provider
        return SettingsSheetState(AgentDraft(.checkThat, liveCheck: live, afterMeeting: AfterMeetingSettings()), turningOn: turningOn)
    }

    @Test func openingChangesNothing() {
        let state = agent(host: "devbox", project: "p-1", turningOn: false)
        #expect(state.changes.isEmpty)
        #expect(state.canSave)
        #expect(state.problem == nil)
    }

    @Test func onlyWhatWasTypedIsWritten() {
        var state = agent(host: "devbox", project: "p-1", turningOn: false)
        state.draft.project = "p-2"
        #expect(state.changes == [.init(key: "live_check_project", value: "p-2")])
        state.draft.project = "p-1"
        #expect(state.changes.isEmpty)
    }

    @Test func anEmptyFieldIsAProblemOnlyOnceSomethingWasTyped() {
        var state = agent(turningOn: true)
        #expect(!state.canSave)
        #expect(state.problem == "Needs an SSH host")     // why the button is off
        #expect(!state.isWrong)
        state.draft.host = "devbox"
        #expect(!state.canSave)
        #expect(state.problem == "Needs a T3 project")
        #expect(state.isWrong)
        state.draft.host = ""
        #expect(state.isWrong)                              // typed, then cleared
        state.draft.host = "devbox"; state.draft.project = "p-1"
        #expect(state.canSave)
        #expect(state.problem == nil)
    }

    @Test func aStoredValueThatCanNeverWorkIsWrongAtOnce() {
        let state = agent(host: "dev box", project: "p-1", turningOn: false)
        #expect(!state.canSave)
        #expect(state.problem != nil)
        #expect(state.isWrong)
    }

    @Test func aClearedFieldCanBeSavedWhenNotTurningOn() {
        var state = agent(host: "devbox", project: "p-1", turningOn: false)
        state.draft.host = ""
        #expect(state.canSave)
        #expect(state.changes == [.init(key: "live_check_host", value: "")])
    }

    // MARK: - Times

    /// A stored time that is no choice is shown as it is: no other one stands in for it.
    @Test func aStoredTimeIsAlwaysAChoice() {
        #expect(SettingsSeconds.choices([60, 120], stored: 90) == [60, 90, 120])
        #expect(SettingsSeconds.choices([60, 120], stored: 120) == [60, 120])
        #expect(SettingsSeconds.choices([0, 60], stored: 45) == [0, 45, 60])
    }

    @Test func timesReadAsBefore() {
        #expect(SettingsSeconds.name(30) == "30 seconds")
        #expect(SettingsSeconds.name(60) == "1 minute")
        #expect(SettingsSeconds.name(90) == "90 seconds")
        #expect(SettingsSeconds.name(300) == "5 minutes")
        #expect(SettingsSeconds.name(3_600) == "60 minutes")
    }
}
