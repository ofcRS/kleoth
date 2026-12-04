import Testing
import Foundation
@testable import KleothCore

/// "Check that" settings and the character sets that keep user input off
/// the remote command line (live-check design §3.6, §3.10). Host names and
/// ids here are invented.
@Suite struct LiveCheckSettingsTests {
    @Test func defaultsAreOffWithAFiveMinuteWindow() {
        let settings = LiveCheckSettings.load(config: [:])
        #expect(settings.enabled == false)
        #expect(settings.windowSeconds == 300)
        #expect(settings.deadlineSeconds == 180)
        #expect(settings.cardSeconds == 0)
        #expect(settings.tailSeconds == 360)
    }

    /// Preparation and background transcription (§11) are opt-ins, like the
    /// feature: on only as the string "true". An absent key is off, so a user
    /// who turned Check that on before they existed gets neither from an update.
    @Test func prepareAndBackgroundAreOnOnlyWhenTurnedOn() {
        let defaults = LiveCheckSettings.load(config: [:])
        #expect(!defaults.prepare)
        #expect(!defaults.backgroundTranscription)
        #expect(!LiveCheckSettings().prepare)
        #expect(!LiveCheckSettings().backgroundTranscription)
        // Check that on from 0.5.11–0.5.13: neither key was ever written.
        let updated = LiveCheckSettings.load(config: ["live_check": "true", "live_check_host": "devbox"])
        #expect(updated.enabled)
        #expect(!updated.prepare)
        #expect(!updated.backgroundTranscription)
        for value in ["", "false", "no", "1", "True", "yes"] {
            let settings = LiveCheckSettings.load(config: ["live_check_prepare": value, "live_check_background_transcription": value])
            #expect(!settings.prepare, "\(value)")
            #expect(!settings.backgroundTranscription, "\(value)")
        }
        let on = LiveCheckSettings.load(config: ["live_check_prepare": " true ", "live_check_background_transcription": "true"])
        #expect(on.prepare)
        #expect(on.backgroundTranscription)
        #expect(LiveCheckSettings.load(config: on.config) == on)
        let off = LiveCheckSettings.load(config: ["live_check_prepare": "false", "live_check_background_transcription": "false"])
        #expect(LiveCheckSettings.load(config: off.config) == off)
        #expect(LiveCheckSettings.Key.all.contains("live_check_prepare"))
        #expect(LiveCheckSettings.Key.all.contains("live_check_background_transcription"))
        // The app's Keychain overlay: a "false" written by a switch wins over
        // config.json's "true", and the other way round.
        #expect(!on.overlaid(with: [LiveCheckSettings.Key.prepare: "false"]).prepare)
        let overlaid = off.overlaid(with: [LiveCheckSettings.Key.prepare: "true"])
        #expect(overlaid.prepare)
        #expect(!overlaid.backgroundTranscription)
    }

    /// Turning Check that on in Settings writes the feature and both switches
    /// on (their captions are right under it); a switch turned off writes "false".
    @Test func turningTheFeatureOnTurnsBothSwitchesOn() {
        let values = LiveCheckSettings.turnedOnValues
        #expect(Set(values.keys) == [LiveCheckSettings.Key.enabled, LiveCheckSettings.Key.prepare, LiveCheckSettings.Key.backgroundTranscription])
        #expect(values.values.allSatisfy { $0 == "true" })
        let updated = LiveCheckSettings.load(config: ["live_check": "true"])
        let turnedOn = updated.overlaid(with: values)
        #expect(turnedOn.enabled && turnedOn.prepare && turnedOn.backgroundTranscription)
        let switchedOff = turnedOn.overlaid(with: [LiveCheckSettings.Key.backgroundTranscription: "false"])
        #expect(switchedOff.prepare && !switchedOff.backgroundTranscription)
    }

    /// The background and the preparation run only while a press could
    /// happen: everything a press needs, the hotkey held included.
    @Test func backgroundAndPreparationNeedEverythingAPressNeeds() {
        let ready = LiveCheckSettings(enabled: true, host: "devbox", project: "11111111-2222-3333-4444-555555555555")
        #expect(ready.readyForPresses(hasScribeKey: true, hotkey: .on))
        #expect(!ready.readyForPresses(hasScribeKey: false, hotkey: .on))
        #expect(!ready.readyForPresses(hasScribeKey: true, hotkey: .off))
        #expect(!ready.readyForPresses(hasScribeKey: true, hotkey: .collides))
        var off = ready
        off.enabled = false
        #expect(!off.readyForPresses(hasScribeKey: true, hotkey: .on))
        var noHost = ready
        noHost.host = ""
        #expect(!noHost.readyForPresses(hasScribeKey: true, hotkey: .on))
        var badProject = ready
        badProject.project = "a project"
        #expect(!badProject.readyForPresses(hasScribeKey: true, hotkey: .on))
        // The hotkey as the app works it out: no shortcut, or the recording one.
        let none: String? = nil
        #expect(LiveCheckHotkey.state(enabled: true, meetingRecording: true, demo: false, shortcut: none, recordShortcut: "⌥⌘R") == .off)
        #expect(LiveCheckHotkey.state(enabled: true, meetingRecording: true, demo: false, shortcut: "⌥⌘R", recordShortcut: "⌥⌘R") == .collides)
    }

    /// The ring holds the press window, and with background transcription
    /// also the longest chunk (300 s), plus 60 s of margin.
    @Test func theRingFollowsTheWindowAndTheBackground() {
        var settings = LiveCheckSettings(backgroundTranscription: true)
        #expect(settings.tailSeconds == 360)
        settings.windowSeconds = 60
        #expect(settings.tailSeconds == 360)
        settings.windowSeconds = 900
        #expect(settings.tailSeconds == 960)
        settings.backgroundTranscription = false
        #expect(settings.tailSeconds == 960)
        settings.windowSeconds = 60
        #expect(settings.tailSeconds == 120)
    }

    @Test func onlyTheLiteralTrueTurnsItOn() {
        for value in ["1", "yes", "TRUE", " "] {
            #expect(LiveCheckSettings.load(config: ["live_check": value]).enabled == false)
        }
        #expect(LiveCheckSettings.load(config: ["live_check": "true"]).enabled)
    }

    @Test func readsEveryKeyTrimmedAndClampsNumbers() {
        let settings = LiveCheckSettings.load(config: [
            "live_check": "true",
            "live_check_host": " devbox ",
            "live_check_project": "11111111-2222-3333-4444-555555555555",
            "live_check_provider": "example_provider",
            "live_check_model": "example-model-1",
            "live_check_ssh_options": "-i ~/.ssh/id_example",
            "live_check_context_file": "~/notes/context.md",
            "live_check_window_seconds": "5000",
            "live_check_card_seconds": "120",
            "live_check_deadline_seconds": "5",
        ])
        #expect(settings.host == "devbox")
        #expect(settings.project == "11111111-2222-3333-4444-555555555555")
        #expect(settings.provider == "example_provider")
        #expect(settings.model == "example-model-1")
        #expect(settings.sshOptions == "-i ~/.ssh/id_example")
        #expect(settings.contextFile == "~/notes/context.md")
        #expect(settings.windowSeconds == 900)
        #expect(settings.cardSeconds == 120)
        #expect(settings.deadlineSeconds == 20)
        #expect(settings.configurationProblem == nil)
    }

    @Test func unparsableNumbersFallBackToDefaults() {
        let settings = LiveCheckSettings.load(config: ["live_check_window_seconds": "five", "live_check_card_seconds": "-3"])
        #expect(settings.windowSeconds == 300)
        #expect(settings.cardSeconds == 0)
    }

    @Test func keychainValuesOverlayTheConfigAndRoundTrip() {
        let base = LiveCheckSettings.load(config: [
            LiveCheckSettings.Key.enabled: "true", LiveCheckSettings.Key.host: "devbox",
            LiveCheckSettings.Key.windowSeconds: "120",
        ])
        #expect(LiveCheckSettings.load(config: base.config) == base)
        let overlaid = base.overlaid(with: [LiveCheckSettings.Key.enabled: "false", LiveCheckSettings.Key.project: "p1"])
        #expect(!overlaid.enabled)
        #expect(overlaid.host == "devbox")
        #expect(overlaid.project == "p1")
        #expect(overlaid.windowSeconds == 120)
        // A cleared field is unset, as in every other Settings section: the
        // config.json value shows again (the Keychain deletes an empty one anyway).
        let cleared = base.overlaid(with: [LiveCheckSettings.Key.host: "", LiveCheckSettings.Key.windowSeconds: " "])
        #expect(cleared.host == "devbox")
        #expect(cleared.windowSeconds == 120)
        // The app reads it from Settings like every other feature.
        #expect(Settings.load(config: [LiveCheckSettings.Key.enabled: "true"]).liveCheck.enabled)
        #expect(!Settings.load(config: [:]).liveCheck.enabled)
    }

    @Test func configurationProblemNamesWhatIsMissing() {
        #expect(LiveCheckSettings().configurationProblem?.contains("SSH host") == true)
        #expect(LiveCheckSettings(host: "devbox").configurationProblem?.contains("T3 project") == true)
        #expect(LiveCheckSettings(host: "devbox", project: "p1", provider: "x").configurationProblem?.contains("both") == true)
        #expect(LiveCheckSettings(host: "dev box", project: "p1").configurationProblem?.contains("SSH host") == true)
        #expect(LiveCheckSettings(host: "devbox", project: "p1", sshOptions: "evil").configurationProblem != nil)
    }

    // MARK: - Validation

    @Test func hostsAcceptAliasesAndUserAtHost() throws {
        #expect(try LiveCheckValidation.host("devbox") == "devbox")
        #expect(try LiveCheckValidation.host("me@dev-1.example.internal") == "me@dev-1.example.internal")
        for bad in ["", "-oProxyCommand=x", "dev box", "dev;rm", "a@b@c", "dev'box", "dev$(x)", "@dev", "dev\n"] {
            #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckValidation.host(bad) }
        }
    }

    @Test func idsAndSlugsRefuseShellCharacters() throws {
        #expect(try LiveCheckValidation.threadId("mcp:0a1b2c3d-0000-4000-8000-00000000abcd") == "mcp:0a1b2c3d-0000-4000-8000-00000000abcd")
        #expect(try LiveCheckValidation.project("/home/me/work") == "/home/me/work")
        #expect(try LiveCheckValidation.slug("vendor/model-1.5", field: "model") == "vendor/model-1.5")
        for bad in ["", "-x", "a b", "a'b", "a\\b", "a;b", "a$b", "a`b", "a\"b", "a|b", "a\nb", String(repeating: "a", count: 300)] {
            #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckValidation.threadId(bad) }
            #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckValidation.slug(bad, field: "model") }
        }
    }

    @Test func titlesAreCleanedNotRefused() {
        #expect(LiveCheckValidation.title("Weekly 'sync'\n\"team\" \\ $(rm) `x`") == "Weekly sync team $(rm) x")
        #expect(LiveCheckValidation.title("--help") == "help")
        let long = LiveCheckValidation.title(String(repeating: "word ", count: 40))
        #expect(long.count <= 80)
        #expect(long.hasSuffix("…"))
        #expect(LiveCheckValidation.title("Планёрка  команды") == "Планёрка команды")
    }

    @Test func sshOptionsSplitLikeAShellAndRefusePositionals() throws {
        #expect(try LiveCheckValidation.sshOptions("") == [])
        #expect(try LiveCheckValidation.sshOptions("-i ~/.ssh/id_example -o IdentityAgent=none")
            == ["-i", "~/.ssh/id_example", "-o", "IdentityAgent=none"])
        #expect(try LiveCheckValidation.sshOptions("-o 'ProxyJump=jump host' -4") == ["-o", "ProxyJump=jump host", "-4"])
        #expect(try LiveCheckValidation.sshOptions("-p2222 -A") == ["-p2222", "-A"])
        #expect(try LiveCheckValidation.sshOptions("-4i key") == ["-4i", "key"])
        // A bare word would become the destination or the remote command.
        for bad in ["otherhost", "-i key extra", "-o", "-i", "-- host", "-o 'unclosed"] {
            #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckValidation.sshOptions(bad) }
        }
    }
}
