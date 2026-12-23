import Testing
@testable import KleothCore

@Suite struct SettingsPageTests {
    @Test func oldPagesLandWhereTheirSettingsWent() {
        let expected: [String: SettingsPage] = [
            "overview": .overview, "general": .general, "meetings": .meetings, "dictation": .dictation,
            "afterMeeting": .automations, "aiApps": .aiAndKeys, "accounts": .aiAndKeys,
            "microphone": .general, "screenRecording": .permissions]
        for (old, page) in expected { #expect(SettingsPage(stored: old) == page, "\(old)") }
        #expect(SettingsPage(stored: nil) == .overview)
        #expect(SettingsPage(stored: "invented") == .overview)
        for page in SettingsPage.allCases { #expect(SettingsPage(stored: page.rawValue) == page) }
    }

    @Test func everyAnchorKnowsItsPage() {
        #expect(SettingsAnchor.transcription.page == .meetings)
        #expect(SettingsAnchor.liveCheck.page == .meetings)
        #expect(SettingsAnchor.covers.page == .summaries)
        for anchor in [SettingsAnchor.provider, .keys, .aiApps] { #expect(anchor.page == .aiAndKeys) }
        #expect(SettingsAnchor.automation(.agent).page == .automations)
        #expect(SettingsAnchor.permission(.calendar).page == .permissions)
    }

    @Test func theSidebarInOrder() {
        #expect(SettingsPage.storageKey == "dev.kleoth.settings.page")
        #expect(SettingsPage.allCases.map(\.title) == [
            "Overview", "General", "Meetings", "Summaries", "Dictation", "AI and Keys", "Automations", "Permissions"])
        #expect(SettingsPage.allCases.map(\.symbol) == [
            "checklist", "gearshape", "person.2.wave.2", "text.alignleft", "mic", "key", "bolt", "hand.raised"])
    }
}
