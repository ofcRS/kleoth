import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingSettingsTests {
    typealias Key = AfterMeetingSettings.Key

    @Test func everythingIsOffByDefault() {
        let settings = AfterMeetingSettings.load(config: [:])
        #expect(settings.enabledActions.isEmpty)
        #expect(settings.commandTimeoutSeconds == 120)
        #expect(settings.notesFileName == "{date} {title}")
        #expect(!settings.remindersEveryone && !settings.notesTranscript && !settings.webhookTranscript)
        #expect(Settings.load(config: [:]).afterMeeting == AfterMeetingSettings())
    }

    @Test func onlyTheStringTrueTurnsAnActionOn() {
        for value in ["1", "yes", "TRUE", "on", ""] {
            #expect(AfterMeetingSettings.load(config: [Key.command: value]).commandEnabled == false, "\(value)")
        }
        let on = AfterMeetingSettings.load(config: [
            Key.command: "true", Key.reminders: "true", Key.notes: "true", Key.webhook: "true",
        ])
        #expect(on.enabledActions == [.notes, .reminders, .webhook, .command])
    }

    @Test func timeoutIsClampedAndBlankPatternFallsBack() {
        #expect(AfterMeetingSettings.load(config: [Key.commandTimeoutSeconds: "1"]).commandTimeoutSeconds == 5)
        #expect(AfterMeetingSettings.load(config: [Key.commandTimeoutSeconds: "99999"]).commandTimeoutSeconds == 3_600)
        #expect(AfterMeetingSettings.load(config: [Key.commandTimeoutSeconds: "abc"]).commandTimeoutSeconds == 120)
        #expect(AfterMeetingSettings.load(config: [Key.commandTimeoutSeconds: " 300 "]).commandTimeoutSeconds == 300)
        #expect(AfterMeetingSettings.load(config: [Key.notesFileName: "   "]).notesFileName == "{date} {title}")
    }

    @Test func configRoundTripsAndTheKeychainWinsWhenSet() {
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = "/usr/local/bin/invented-hook"
        settings.commandTimeoutSeconds = 45
        settings.notesFolder = "~/Invented Vault"
        settings.webhookURL = "https://hooks.example.test/kleoth"
        settings.webhookSecret = "invented-secret"
        #expect(AfterMeetingSettings.load(config: settings.config) == settings)

        let file = AfterMeetingSettings.load(config: [
            Key.commandPath: "/from/config", Key.notesFolder: "/vault", Key.webhookSecret: "from-config",
            Key.webhook: "true", Key.notes: "true",
        ])
        // Only the keys the app ever set (the Keychain item drops the rest).
        let keychain = [Key.commandPath: "/from/keychain", Key.webhookSecret: AfterMeetingSettings.clearedValue,
                        Key.webhook: "false"]
        let merged = file.overlaid(with: keychain)
        #expect(merged.commandPath == "/from/keychain")
        #expect(merged.notesFolder == "/vault")              // never set in the app: config.json's shows
        #expect(merged.notesEnabled)
        #expect(merged.webhookSecret.isEmpty)                // cleared in the app stays cleared (review item 9)
        #expect(!merged.webhookEnabled)                      // off in the app stays off
    }

    @Test func aRelativePathIsNoPath() {
        var settings = AfterMeetingSettings()
        settings.commandPath = "bin/invented"
        settings.notesFolder = "Notes"
        #expect(settings.commandURL == nil)
        #expect(settings.notesFolderURL == nil)
        #expect(settings.notesFolderProblem?.contains("full path") == true)
        #expect(AfterMeetingCommand.problem(path: "bin/invented")?.contains("full path") == true)
        #expect(AfterMeetingCommand.problem(path: "~/bin/invented-missing")?.contains("There is no file") == true)
    }

    @Test func pathsExpandTheHomeFolder() {
        var settings = AfterMeetingSettings()
        settings.commandPath = "~/bin/invented"
        settings.notesFolder = "~/Notes"
        #expect(settings.commandURL?.path == NSHomeDirectory() + "/bin/invented")
        #expect(settings.notesFolderURL?.path == NSHomeDirectory() + "/Notes")
        settings.commandPath = "  "
        #expect(settings.commandURL == nil)
    }

    @Test func storedKeysAreSnakeCaseWithoutAcronyms() {
        for key in Key.all {
            #expect(key.hasPrefix("after_meeting_"))
            #expect(key == key.lowercased())
        }
        #expect(Set(Key.all).count == Key.all.count)
    }
}
