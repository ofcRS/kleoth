import Testing
import Foundation
@testable import KleothCore

@Suite struct SettingsTests {
    @Test func defaultInitDisablesAutoTranscribe() {
        let settings = Settings(outputDir: URL(fileURLWithPath: "/tmp"), defaultModel: "m")
        #expect(settings.autoTranscribe == false)
    }

    @Test func loadParsesAutoTranscribeTrue() {
        let settings = Settings.load(config: ["auto_transcribe": "true"])
        #expect(settings.autoTranscribe == true)
    }

    @Test func loadDefaultsAutoTranscribeToFalseWhenAbsent() {
        let settings = Settings.load(config: [:])
        #expect(settings.autoTranscribe == false)
    }

    @Test func loadTreatsMalformedAutoTranscribeAsFalse() {
        #expect(Settings.load(config: ["auto_transcribe": "1"]).autoTranscribe == false)
        #expect(Settings.load(config: ["auto_transcribe": "yes"]).autoTranscribe == false)
        #expect(Settings.load(config: ["auto_transcribe": "TRUE"]).autoTranscribe == false)
        #expect(Settings.load(config: ["auto_transcribe": ""]).autoTranscribe == false)
    }

    // MARK: - Meetings folder (the CLI's; the app's Keychain pick overlays it)

    @Test func outputDirComesFromConfigElseKleothInHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(Settings.load(config: [:]).outputDir.path == home.appendingPathComponent("Kleoth").path)
        #expect(Settings.load(config: ["output_dir": "  "]).outputDir.path == home.appendingPathComponent("Kleoth").path)
        #expect(Settings.load(config: ["output_dir": "/Volumes/Notes/Meetings"]).outputDir.path == "/Volumes/Notes/Meetings")
        #expect(Settings.load(config: ["output_dir": "~/Meetings"]).outputDir.path == NSHomeDirectory() + "/Meetings")
        // A relative path is the home folder's, never the working directory's (meetings are written there too).
        #expect(Settings.load(config: ["output_dir": "Meetings/2026"]).outputDir.path == home.appendingPathComponent("Meetings/2026").path)
        #expect(Settings.load(config: ["output_dir": "./Meetings/../Notes"]).outputDir.path == home.appendingPathComponent("Notes").path)
    }

    // MARK: - Microphone (the pill menu's pick, 2026-09-09)

    @Test func loadParsesInputDevice() {
        #expect(Settings.load(config: ["input_device": "BuiltInMicrophoneDevice"]).inputDeviceId == "BuiltInMicrophoneDevice")
    }

    @Test func loadTreatsAutoOrEmptyInputDeviceAsNil() {
        #expect(Settings.load(config: [:]).inputDeviceId == nil)
        #expect(Settings.load(config: ["input_device": ""]).inputDeviceId == nil)
        #expect(Settings.load(config: ["input_device": "auto"]).inputDeviceId == nil)
        #expect(Settings.load(config: ["input_device": "Auto"]).inputDeviceId == nil)
    }

    // MARK: - Dictation keys (design §3.12 / §6.1)

    @Test func defaultInitDisablesDictationAndUsesPolishModel() {
        let settings = Settings(outputDir: URL(fileURLWithPath: "/tmp"), defaultModel: "m")
        #expect(settings.dictationEnabled == false)
        #expect(settings.dictationModel == DictationDefaults.polishModel)
    }

    @Test func loadParsesDictationEnabledStrictTrue() {
        #expect(Settings.load(config: ["dictation_enabled": "true"]).dictationEnabled == true)
        #expect(Settings.load(config: [:]).dictationEnabled == false)
        #expect(Settings.load(config: ["dictation_enabled": "1"]).dictationEnabled == false)
        #expect(Settings.load(config: ["dictation_enabled": "yes"]).dictationEnabled == false)
        #expect(Settings.load(config: ["dictation_enabled": "TRUE"]).dictationEnabled == false)
        #expect(Settings.load(config: ["dictation_enabled": ""]).dictationEnabled == false)
    }

    @Test func loadDefaultsDictationModelWhenAbsent() {
        #expect(Settings.load(config: [:]).dictationModel == DictationDefaults.polishModel)
        #expect(Settings.load(config: ["dictation_model": ""]).dictationModel == DictationDefaults.polishModel)
    }

    @Test func loadOverridesDictationModelFromConfig() {
        let settings = Settings.load(config: ["dictation_model": "deepseek/deepseek-v4-flash"])
        #expect(settings.dictationModel == "deepseek/deepseek-v4-flash")
    }

    @Test func loadParsesDictationPolishAlwaysStrictTrue() {
        #expect(Settings(outputDir: URL(fileURLWithPath: "/tmp"), defaultModel: "m").dictationPolishAlways == false)
        #expect(Settings.load(config: ["dictation_polish_always": "true"]).dictationPolishAlways == true)
        #expect(Settings.load(config: [:]).dictationPolishAlways == false)
        #expect(Settings.load(config: ["dictation_polish_always": "1"]).dictationPolishAlways == false)
        #expect(Settings.load(config: ["dictation_polish_always": "TRUE"]).dictationPolishAlways == false)
    }

    /// The field context (dictation-context design §3.1, §4.1) is the reverse
    /// of the strict opt-ins: on by default, so only the literal lowercase
    /// `"false"` turns it off — absent, empty or malformed values keep it on.
    @Test func dictationContextIsOnUnlessFalse() {
        #expect(Settings(outputDir: URL(fileURLWithPath: "/tmp"), defaultModel: "m").dictationContext == true)
        #expect(Settings.load(config: [:]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": "true"]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": "garbage"]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": "False"]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": "0"]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": ""]).dictationContext == true)
        #expect(Settings.load(config: ["dictation_context": "false"]).dictationContext == false)
    }

    @Test func defaultModelComesFromModelCatalog() {
        #expect(Settings.load(config: [:]).defaultModel == ModelCatalog.defaultModel)
        #expect(Settings.load(config: [:]).defaultModel == "z-ai/glm-5.3-flash")
    }

    // MARK: - Call detection (meetings-in-the-pill §4.1)

    @Test func meetingDetectionIsAStrictOptIn() {
        #expect(Settings.load(config: [:]).meetingDetection == false)
        #expect(Settings.load(config: ["meeting_detection": "true"]).meetingDetection == true)
        #expect(Settings.load(config: ["meeting_detection": "1"]).meetingDetection == false)
        #expect(Settings.load(config: ["meeting_detection": "TRUE"]).meetingDetection == false)
    }

    @Test func meetingDetectionIgnoredParsesAndTolerates() {
        #expect(Settings.load(config: [:]).meetingDetectionIgnored.isEmpty)
        let parsed = Settings.load(config: ["meeting_detection_ignored": #"{"app:com.hnc.Discord":"Discord","browser:com.google.Chrome":"Chrome"}"#]).meetingDetectionIgnored
        #expect(parsed == ["app:com.hnc.Discord": "Discord", "browser:com.google.Chrome": "Chrome"])
        #expect(Settings.load(config: ["meeting_detection_ignored": "not json"]).meetingDetectionIgnored.isEmpty)
        #expect(Settings.load(config: ["meeting_detection_ignored": #"["a"]"#]).meetingDetectionIgnored.isEmpty)
        #expect(MeetingDetectionIgnored.parse(MeetingDetectionIgnored.encode(parsed)) == parsed)
        #expect(MeetingDetectionIgnored.encode([:]) == "{}")
    }
}
