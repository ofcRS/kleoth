import Foundation
import Testing
@testable import KleothCore

/// Settings → Overview (design 2026-12-08 §6): one plain line per feature,
/// Ready / Off / Needs X, and where its control is.
@Suite struct SetupOverviewTests {
    func facts(
        modelDownloaded: Bool = false, autoTranscribe: Bool = false, elevenLabs: Bool = false, summaries: Result<String, ProviderError>? = nil,
        afterMeeting: AfterMeetingSetup = AfterMeetingSetup(settings: AfterMeetingSettings()),
        liveCheck: FeatureReadiness = .off, connectedApps: [AIApp] = []
    ) -> SetupOverview.Facts {
        SetupOverview.Facts(onDeviceModelDownloaded: modelDownloaded, autoTranscribe: autoTranscribe,
                            hasElevenLabsKey: elevenLabs, summaries: summaries, afterMeeting: afterMeeting,
                            liveCheck: liveCheck, connectedApps: connectedApps)
    }

    func row(_ rows: [SetupOverview.Row], _ target: SetupOverview.Target) throws -> SetupOverview.Row {
        try #require(rows.first { $0.target == target })
    }

    @Test func aFreshInstallReadsAsItIs() throws {
        let rows = SetupOverview.rows(facts())
        #expect(try row(rows, .transcription).state == .needs("Not downloaded yet"))
        #expect(try row(rows, .transcription).detail == nil)
        #expect(try row(rows, .cloudTranscription).state == .off)
        #expect(try row(rows, .summaries).state == nil)                   // still looking for a provider
        for action in AfterMeetingAction.runOrder {
            #expect(try row(rows, .afterMeeting(action)).state == .off)
        }
        #expect(try row(rows, .liveCheck).state == .off)
        #expect(try row(rows, .aiApps).state == .off)
        // Every row says in one line what the feature does.
        #expect(rows.allSatisfy { !$0.description.isEmpty && !$0.description.contains("\n") })
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func eachLineSaysWhatItNeeds() throws {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.webhookEnabled = true
        settings.webhookURL = "https://hooks.example.test/k"
        let rows = SetupOverview.rows(facts(
            modelDownloaded: true, elevenLabs: true, summaries: .failure(.noProvider),
            afterMeeting: AfterMeetingSetup(settings: settings), liveCheck: .needs("Needs a T3 project"),
            connectedApps: [.claudeCode, .cursor]))
        #expect(try row(rows, .cloudTranscription).state == .ready)
        let summaries = try row(rows, .summaries)
        #expect(summaries.state == .needs(ProviderError.noProvider.localizedDescription))
        #expect(try row(rows, .afterMeeting(.notes)).state == .needs("Needs a folder"))
        #expect(try row(rows, .afterMeeting(.webhook)).state == .ready)
        #expect(try row(rows, .liveCheck).state == .needs("Needs a T3 project"))
        let apps = try row(rows, .aiApps)
        #expect(apps.state == .ready)
        #expect(apps.detail == "Claude Code, Cursor")
    }

    @Test func summariesNameTheirProvider() throws {
        let rows = SetupOverview.rows(facts(summaries: .success("Claude Code")))
        let summaries = try row(rows, .summaries)
        #expect(summaries.state == .ready)
        #expect(summaries.detail == "With Claude Code")
    }

    @Test func transcriptionSaysWhetherItRunsByItself() throws {
        let on = try row(SetupOverview.rows(facts(modelDownloaded: true, autoTranscribe: true)), .transcription)
        #expect(on.state == .ready)
        #expect(on.description == "Turns each meeting you record into text, on this Mac.")
        let off = try row(SetupOverview.rows(facts(modelDownloaded: true, autoTranscribe: false)), .transcription)
        #expect(off.description == "Turns a meeting into text on this Mac, when you ask.")
    }

    @Test func rowsSayTasks() {
        for row in SetupOverview.rows(facts()) {
            #expect(!row.description.localizedCaseInsensitiveContains("action item"), "\(row.description)")
        }
    }
}
