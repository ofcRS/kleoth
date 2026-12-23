import Foundation
import Testing
@testable import KleothCore

/// Settings → Overview: a row per feature with its state and where its control is.
@Suite struct SettingsOverviewTests {
    func facts(_ change: (inout SettingsOverview.Facts) -> Void = { _ in }) -> SettingsOverview.Facts {
        var facts = SettingsOverview.Facts(
            modelDownloaded: false, autoTranscribe: false, hasElevenLabsKey: false, summaries: nil,
            coverEngine: nil, coverEngines: [:], coversAutomatic: true, afterMeeting: AfterMeetingSetup(settings: AfterMeetingSettings()),
            dictation: .off, dictationAI: .notSetUp, localServer: ProviderSettings.defaultLocalServerURL,
            liveCheck: .off, hasContextFile: false, connectedApps: [], permissions: [:])
        change(&facts)
        return facts
    }

    func row(_ title: String, _ facts: SettingsOverview.Facts) throws -> SettingsOverview.Row {
        try #require(SettingsOverview.rows(facts).first { $0.title == title })
    }

    var everythingOn: SettingsOverview.Facts {
        facts {
            $0.modelDownloaded = true
            $0.autoTranscribe = true
            $0.hasElevenLabsKey = true
            $0.summaries = .success(.claudeCode)
            $0.coverEngine = .openRouter
            $0.coverEngines = [.openRouter: .available(detail: "API key set")]
            var settings = AfterMeetingSettings()
            settings.notesEnabled = true
            settings.notesFolder = "/tmp/invented-notes"
            settings.remindersEnabled = true
            settings.promptEnabled = true
            settings.promptText = "List the invented risks."
            $0.afterMeeting = AfterMeetingSetup(settings: settings, remindersAccess: true)
            $0.dictation = .ready
            $0.liveCheck = .ready
            $0.connectedApps = [.claudeCode, .cursor]
            $0.permissions = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, .allowed) })
            $0.permissions[.callAudio] = .unknown
        }
    }

    /// Every switch on, nothing it needs there.
    var everythingLacking: SettingsOverview.Facts {
        facts {
            $0.summaries = .failure(.noProvider)
            $0.coverEngine = .codex
            $0.coverEngines = [.codex: .unavailable(reason: "Not installed")]
            var settings = AfterMeetingSettings()
            settings.notesEnabled = true
            settings.remindersEnabled = true
            settings.webhookEnabled = true
            settings.agentEnabled = true
            settings.promptEnabled = true
            settings.commandEnabled = true
            $0.afterMeeting = AfterMeetingSetup(settings: settings)
            $0.dictation = .needs("Needs an ElevenLabs key")
            $0.liveCheck = .needs("Needs a T3 project")
            $0.permissions = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, .refused) })
            $0.permissions[.callAudio] = .unknown
        }
    }

    @Test func aFreshInstall() throws {
        let fresh = facts()
        let transcript = try row("Transcript", fresh)
        #expect(transcript.state == .needs("Not downloaded yet"))
        #expect(transcript.detail == nil)
        let summary = try row("Summary and tasks", fresh)
        #expect(summary.state == nil)
        #expect(summary.detail == "Looking for an AI provider…")
        for title in ["Cover", "Automations", "Dictation", "Check that", "Cloud transcription", "Your AI apps"] {
            #expect(try row(title, fresh).state == .off, "\(title)")
        }
        #expect(try row("Your AI apps", fresh).detail == "Not connected")
        #expect(try row("Automations", fresh).line == "Notes folder, Reminders, Webhook, Your agent, Your prompt, Command")
    }

    /// Everyone who gets something is named, and only then.
    @Test func whatYouCanStartNamesWhoGetsWhat() throws {
        let there = URL(string: "http://devbox.example.test:11434/v1")!
        for (ai, server, line) in [
            (AIInUse.named(.claudeCode), there, "Hold fn and shift. The sound goes to ElevenLabs, the text to Claude Code."),
            (.named(.localServer), there, "Hold fn and shift. The sound goes to ElevenLabs, the text to your local server."),
            (.named(.localServer), ProviderSettings.defaultLocalServerURL, "Hold fn and shift. The sound goes to ElevenLabs. The text stays on this Mac."),
            (.notSetUp, there, "Hold fn and shift. The sound goes to ElevenLabs. No AI is set up, so the text is pasted as heard."),
        ] {
            #expect(try row("Dictation", facts { $0.dictationAI = ai; $0.localServer = server }).line == line)
        }
        #expect(try row("Check that", facts()).line == "Asks your agent during a call. ElevenLabs gets the sound, your agent the words and the invite.")
        #expect(try row("Check that", facts { $0.hasContextFile = true }).line
            == "Asks your agent during a call. ElevenLabs gets the sound, your agent the words, the invite and your context file.")
    }

    @Test func theRowsInOrder() {
        let rows = SettingsOverview.rows(everythingOn)
        #expect(rows.filter { $0.group == .afterMeeting }.map(\.title) == ["Transcript", "Summary and tasks", "Cover", "Automations"])
        #expect(rows.filter { $0.group == .onRequest }.map(\.title) == ["Dictation", "Check that", "Cloud transcription", "Your AI apps"])
        #expect(rows.filter { $0.group == .macOS }.map(\.title) == ["Allowed"])
        #expect(SettingsOverview.Group.allCases.map(\.rawValue) == [
            "What Kleoth does after each meeting", "What you can start", "What macOS allows"])
    }

    @Test func transcriptSaysWhenItRuns() throws {
        var known = facts { $0.modelDownloaded = true; $0.autoTranscribe = true }
        let on = try row("Transcript", known)
        #expect(on.state == .ready)
        #expect(on.line == "Written on this Mac.")
        #expect(on.detail == nil)
        #expect(on.anchor == .transcription)
        known.autoTranscribe = false
        let off = try row("Transcript", known)
        #expect(off.state == .ready)
        #expect(off.line == "Written on this Mac.")
        #expect(off.detail == "When you ask")
    }

    @Test func noAIGoesWhereOneIsSetUp() throws {
        let none = try row("Summary and tasks", facts { $0.summaries = .failure(.noProvider) })
        #expect(none.state == .needs("No AI is set up"))
        #expect(none.anchor == .provider)
        // In short: what to do is on the page the button opens.
        let server = URL(string: "http://devbox.example.test:11434/v1")!
        for (error, short) in [
            (ProviderError.notInstalled(tool: "Codex"), "Codex is not installed"), (.notSignedIn(tool: "Codex"), "Codex is not signed in"),
            (.notSignedIn(tool: "Claude Code"), "Claude Code is not signed in"), (.unreachable(url: server), "No server at http://devbox.example.test:11434"),
            (.backend("The local server lists no models — run `ollama pull <model>` first."), "The local server lists no models"),
            (.backend("Codex did not answer."), "Codex did not answer"), (.timedOut, "The AI provider did not answer in time"),
        ] {
            let lacking = try row("Summary and tasks", facts { $0.summaries = .failure(error) })
            #expect(lacking.state == .needs(short))
            #expect(lacking.anchor == .provider)
        }
        let codex = try row("Summary and tasks", facts { $0.summaries = .success(.codex) })
        #expect(codex.state == .ready)
        #expect(codex.line == "Written by Codex. The transcript goes to it.")
        #expect(codex.page == .summaries)
        #expect(codex.anchor == nil)
    }

    @Test func coversNeedAnAI() throws {
        var known = facts {
            $0.coverEngine = .codex
            $0.coverEngines = Dictionary(uniqueKeysWithValues: CoverEngine.allCases.map { ($0, .available(detail: "")) })
            $0.summaries = .failure(.noProvider)
        }
        let none = try row("Cover", known)
        #expect(none.state == .needs("Needs a working AI"))
        #expect(none.anchor == .provider)
        known.summaries = nil
        #expect(try row("Cover", known).state == nil)
        #expect(try row("Cover", known).detail == "Looking for an AI provider…")
        known.summaries = .success(.claudeCode)
        let ready = try row("Cover", known)
        #expect(ready.state == .ready)
        #expect(ready.line == "Drawn by Codex, from a scene Claude Code writes.")
        #expect(ready.detail == nil)
        #expect(ready.anchor == .covers)
        known.coversAutomatic = false
        let asked = try row("Cover", known)
        #expect(asked.state == .ready)
        #expect(asked.line == ready.line)
        #expect(asked.detail == "When you ask")
        known.coverEngine = .openRouter
        #expect(try row("Cover", known).line == "Drawn by OpenRouter, from a scene Claude Code writes.")
        known.coverEngine = .localServer
        #expect(try row("Cover", known).line == "Drawn by your local server, from a scene Claude Code writes.")
        known.coverEngine = nil
        let off = try row("Cover", known)
        #expect(off.state == .off)
        #expect(off.line == "Draws a picture for each meeting.")
        #expect(off.detail == nil)
        #expect(off.anchor == .covers)
    }

    @Test func coversNeedAnEngineThatCanDraw() throws {
        var known = facts {
            $0.summaries = .success(.claudeCode)
            $0.coverEngine = .openRouter
            $0.coverEngines = [
                .openRouter: .unavailable(reason: "No API key"),
                .codex: .unavailable(reason: "Not signed in"),
                .localServer: .unavailable(reason: "No server at http://devbox.example.test:11434")]
        }
        let openRouter = try row("Cover", known)
        #expect(openRouter.state == .needs("Needs an OpenRouter key"))
        #expect(openRouter.page == .aiAndKeys)
        #expect(openRouter.anchor == .keys)
        #expect(openRouter.line == "Draws a picture for each meeting.")
        #expect(openRouter.detail == nil)
        known.coverEngine = .codex
        #expect(try row("Cover", known).state == .needs("Codex: Not signed in"))
        #expect(try row("Cover", known).anchor == .covers)
        known.coverEngine = .localServer
        #expect(try row("Cover", known).state == .needs("No server at http://devbox.example.test:11434"))
        #expect(try row("Cover", known).anchor == .provider)

        // Only the chosen engine counts.
        known.coverEngine = .codex
        known.coverEngines[.codex] = .available(detail: "Codex · signed in")
        #expect(try row("Cover", known).state == .ready)
        // Off needs nothing.
        known.coverEngine = nil
        #expect(try row("Cover", known).state == .off)
    }

    @Test func aCoverEngineStillLookedUpIsNotReady() throws {
        var known = facts {
            $0.summaries = .success(.claudeCode)
            $0.coverEngine = .codex
            $0.coverEngines = [.openRouter: .available(detail: "API key set")]
        }
        let looking = try row("Cover", known)
        #expect(looking.state == nil)
        #expect(looking.detail == "Looking for Codex…")
        #expect(looking.anchor == .covers)
        // What is known to be missing is said before what is still looked up, the AI first.
        known.summaries = .failure(.noProvider)
        #expect(try row("Cover", known).state == .needs("Needs a working AI"))
        known.summaries = nil
        known.coverEngines[.codex] = .unavailable(reason: "Not installed")
        #expect(try row("Cover", known).state == .needs("Codex: Not installed"))
        known.summaries = .failure(.noProvider)
        #expect(try row("Cover", known).state == .needs("Needs a working AI"))
    }

    @Test func automationsNameWhatIsOn() throws {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = "/tmp/invented-notes"
        settings.remindersEnabled = true
        let known = facts { $0.afterMeeting = AfterMeetingSetup(settings: settings, remindersAccess: true) }
        let automations = try row("Automations", known)
        #expect(automations.state == .ready)
        #expect(automations.detail == "2 on")
        #expect(automations.line == "Notes folder, Reminders")
        #expect(automations.page == .automations)
        #expect(SettingsOverview.rows(known).filter { $0.page == .automations }.count == 1)
    }

    @Test func anAutomationThatLacksSomethingHasItsOwnRow() throws {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = "/tmp/invented-notes"
        settings.webhookEnabled = true
        let known = facts { $0.afterMeeting = AfterMeetingSetup(settings: settings) }
        // It runs as if off, so the first row doesn't count it.
        #expect(try row("Automations", known).detail == "1 on")
        #expect(try row("Automations", known).line == "Notes folder")
        let webhook = try row("Webhook", known)
        #expect(webhook.group == .afterMeeting)
        #expect(webhook.state == .needs("Needs a webhook URL"))
        #expect(webhook.anchor == .automation(.webhook))
    }

    /// The prompt's answer is written by the AI that writes summaries.
    @Test func thePromptAlsoNeedsAnAI() throws {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = "/tmp/invented-notes"
        settings.promptEnabled = true
        settings.promptText = "List the invented risks."
        let setup = AfterMeetingSetup(settings: settings)
        for error in [ProviderError.noProvider, .notSignedIn(tool: "Codex")] {
            let known = facts { $0.afterMeeting = setup; $0.summaries = .failure(error) }
            #expect(try row("Automations", known).detail == "1 on")
            #expect(try row("Automations", known).line == "Notes folder")
            let prompt = try row("Your prompt", known)
            #expect(prompt.state == .needs("Needs a working AI"))
            #expect(prompt.page == .aiAndKeys)
            #expect(prompt.anchor == .provider)
        }
        // Not known to be missing: it counts as on.
        for summaries in [nil, .success(AIProvider.codex)] as [Result<AIProvider, ProviderError>?] {
            let known = facts { $0.afterMeeting = setup; $0.summaries = summaries }
            #expect(try row("Automations", known).detail == "2 on")
            #expect(!SettingsOverview.rows(known).contains { $0.title == "Your prompt" })
        }
        // Its own text is said first, where it is typed.
        settings.promptText = ""
        let without = try row("Your prompt", facts {
            $0.afterMeeting = AfterMeetingSetup(settings: settings)
            $0.summaries = .failure(.noProvider)
        })
        #expect(without.state == .needs("Needs a prompt"))
        #expect(without.anchor == .automation(.prompt))
    }

    @Test func cloudTranscriptionNeedsAKey() throws {
        let without = try row("Cloud transcription", facts())
        #expect(without.state == .off)
        #expect(without.detail == "Add an ElevenLabs key to use it")
        #expect(without.anchor == .keys)
        #expect(without.line == "Sends a meeting's sound to ElevenLabs, when you ask.")
        let with = try row("Cloud transcription", facts { $0.hasElevenLabsKey = true })
        #expect(with.state == .ready)
        #expect(with.detail == nil)
    }

    @Test func whatYouCanStartShowsItsState() throws {
        let known = facts {
            $0.dictation = .needs("Needs an ElevenLabs key")
            $0.liveCheck = .needs("Needs a T3 project")
            $0.connectedApps = [.claudeCode, .cursor]
        }
        let dictation = try row("Dictation", known)
        #expect(dictation.state == .needs("Needs an ElevenLabs key"))
        #expect(dictation.page == .dictation)
        let check = try row("Check that", known)
        #expect(check.state == .needs("Needs a T3 project"))
        #expect(check.line == "Asks your agent during a call. ElevenLabs gets the sound, your agent the words and the invite.")
        #expect(check.anchor == .liveCheck)
        let apps = try row("Your AI apps", known)
        #expect(apps.state == .ready)
        #expect(apps.detail == "Claude Code, Cursor")
        #expect(apps.anchor == .aiApps)
    }

    @Test func whatMacOSAllows() throws {
        var known = facts {
            $0.dictation = .needs("Needs Accessibility access")
            $0.permissions = [.microphone: .refused, .callAudio: .unknown, .accessibility: .refused,
                              .screenRecording: .notAsked, .calendar: .allowed, .reminders: .notAsked]
        }
        var rows = SettingsOverview.rows(known).filter { $0.group == .macOS }
        #expect(rows.map(\.title) == ["Microphone", "Accessibility", "Allowed", "Not allowed"])
        #expect(rows.map(\.state) == [.needs("Not allowed"), .needs("Not allowed"), .ready, .off])
        #expect(rows.map(\.line) == [nil, nil, "Calendar", "Screen Recording, Reminders"])
        #expect(rows.map(\.anchor) == [.permission(.microphone), .permission(.accessibility), nil, nil])

        // Accessibility is needed only for dictation, Reminders only for its automation.
        known.dictation = .off
        var settings = AfterMeetingSettings()
        settings.remindersEnabled = true
        known.afterMeeting = AfterMeetingSetup(settings: settings)
        rows = SettingsOverview.rows(known).filter { $0.group == .macOS }
        #expect(rows.map(\.title) == ["Microphone", "Reminders", "Allowed", "Not allowed"])
        #expect(rows.map(\.line) == [nil, nil, "Calendar", "Accessibility, Screen Recording"])

        // macOS never says about call audio, so no row names it, and nothing is claimed for a state not read.
        for facts in [known, everythingOn, everythingLacking] {
            #expect(!SettingsOverview.rows(facts).contains { ($0.title + ($0.line ?? "")).contains("Call audio") })
        }
        #expect(SettingsOverview.rows(facts()).filter { $0.group == .macOS }.isEmpty)
    }

    @Test func everyRowHoldsTogether() {
        for facts in [facts(), everythingOn, everythingLacking] {
            let rows = SettingsOverview.rows(facts)
            #expect(rows.count >= 8)
            #expect(Set(rows.map(\.id)).count == rows.count)
            for row in rows {
                #expect(row.line?.contains("\n") != true, "\(row.id)")
                #expect((row.line ?? "").split(separator: " ").count <= 30, "\(row.id)")
                if let anchor = row.anchor { #expect(anchor.page == row.page, "\(row.id)") }
                if case .needs = row.state { #expect(row.anchor != nil || row.page == .dictation, "\(row.id)") }
            }
        }
    }
}
