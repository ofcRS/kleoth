import Foundation
import Testing
@testable import KleothCore

@Suite struct PermissionTests {
    @Test func eachStateHasItsButtons() {
        for permission in Permission.allCases where permission != .accessibility {
            #expect(permission.buttons(.allowed) == [], "\(permission)")
            #expect(permission.buttons(.notAsked) == [.allow], "\(permission)")
            #expect(permission.buttons(.refused) == [.openSystemSettings], "\(permission)")
            #expect(permission.buttons(.unknown) == [.allow, .openSystemSettings], "\(permission)")
        }
    }

    /// macOS doesn't tell whether it was asked for.
    @Test func accessibilityOffersBothUntilAllowed() {
        #expect(Permission.accessibility.buttons(.allowed) == [])
        for state in [Permission.State.notAsked, .refused, .unknown] {
            #expect(Permission.accessibility.buttons(state) == [.allow, .openSystemSettings], "\(state)")
        }
    }

    @Test func eachOpensItsPaneOfSystemSettings() {
        let panes: [Permission: String] = [
            .microphone: "Microphone", .callAudio: "ScreenCapture", .accessibility: "Accessibility",
            .screenRecording: "ScreenCapture", .calendar: "Calendars", .reminders: "Reminders"]
        for permission in Permission.allCases {
            #expect(permission.systemSettings.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_" + (panes[permission] ?? "?"))
        }
    }

    @Test func titles() {
        #expect(Permission.allCases.map(\.title) == [
            "Microphone", "Call audio", "Accessibility", "Screen Recording", "Calendar", "Reminders"])
    }

    @Test func dictationNamesTheFirstThingItLacks() {
        for hasKey in [true, false] {
            for isTrusted in [true, false] {
                #expect(DictationSetup.readiness(isOn: false, hasKey: hasKey, isTrusted: isTrusted) == .off)
            }
        }
        #expect(DictationSetup.readiness(isOn: true, hasKey: false, isTrusted: false) == .needs("Needs an ElevenLabs key"))
        #expect(DictationSetup.readiness(isOn: true, hasKey: false, isTrusted: true) == .needs("Needs an ElevenLabs key"))
        #expect(DictationSetup.readiness(isOn: true, hasKey: true, isTrusted: false) == .needs("Needs Accessibility access"))
        #expect(DictationSetup.readiness(isOn: true, hasKey: true, isTrusted: true) == .ready)
    }
}
