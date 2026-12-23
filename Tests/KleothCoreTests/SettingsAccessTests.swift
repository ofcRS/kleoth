import Testing
import Foundation
@testable import KleothCore

/// The settings item's pure decisions (design 2026-12-09): a failed read is
/// "unavailable", never "no value"; writes go through only after a read did;
/// closing Settings writes only what the user changed; a model map is merged
/// into the freshest stored one.
@Suite struct SettingsReadOutcomeTests {
    private static func json(_ values: [String: String]) -> Data {
        try! JSONEncoder().encode(values)
    }

    @Test func aReadItemDecodesToItsValues() {
        let outcome = SettingsReadOutcome.classify(status: 0, data: Self.json(["default_model": "a/b"]))
        #expect(outcome == .loaded(["default_model": "a/b"]))
    }

    @Test func onlyItemNotFoundIsMissing() {
        #expect(SettingsReadOutcome.classify(status: -25300, data: nil) == .missing)
    }

    /// Every status the owner's logs showed after an update: a cancelled or
    /// denied prompt, sleep, no UI allowed, refused. None of them is "no value".
    @Test(arguments: [Int32(-128), -25308, -25293, -60008, -25291, -34018, -67068])
    func everyFailureIsUnavailable(status: Int32) {
        #expect(SettingsReadOutcome.classify(status: status, data: nil) == .unavailable(status: status))
    }

    /// An item Kleoth can't decode is never rebuilt over (the old reader fell
    /// back to the legacy migration, which wrote a new item over it).
    @Test func anUndecodableItemIsUnavailableNotRebuilt() {
        #expect(SettingsReadOutcome.classify(status: 0, data: Data("not json".utf8)) == .unavailable(status: -26275))
        #expect(SettingsReadOutcome.classify(status: 0, data: Data(#"{"a":1}"#.utf8)) == .unavailable(status: -26275))
        #expect(SettingsReadOutcome.classify(status: 0, data: nil) == .unavailable(status: -26275))
    }

    /// A write the Keychain refused: one line with its cause, for Settings
    /// and the popover.
    @Test func aRefusedWriteSaysItWasNotSaved() {
        #expect(SettingsKeychainStatus.writeFailureMessage(-25308)
                == "Your last change wasn't saved (the Keychain is locked).")
        #expect(SettingsKeychainStatus.writeFailureMessage(-128)
                == "Your last change wasn't saved (the Keychain prompt was cancelled).")
        #expect(SettingsKeychainStatus.writeFailureMessage(-61)
                == "Your last change wasn't saved (Keychain error -61).")
    }

    @Test func statusesHavePlainWords() {
        #expect(SettingsKeychainStatus.describe(-128).contains("cancelled or denied"))
        #expect(SettingsKeychainStatus.describe(-25308).contains("asleep"))
        #expect(SettingsKeychainStatus.describe(-1) == "Keychain error -1.")
    }
}

@Suite struct SettingsLegacyMigrationTests {
    @Test func readsAreFoldedAndOnlyReadItemsDeleted() {
        let plan = SettingsLegacyMigration.plan([
            (account: "openrouter_api_key", read: .value("k")),
            (account: "output_dir", read: .absent),
            (account: "default_model", read: .value("m")),
        ])
        #expect(plan == .migrate(values: ["openrouter_api_key": "k", "default_model": "m"],
                                 delete: ["openrouter_api_key", "default_model"]))
    }

    /// The old migration returned the values it found and the app ran on
    /// them as if read; a denied legacy item must make the settings unavailable.
    @Test func anUnreadableLegacyItemMakesTheSettingsUnavailable() {
        let plan = SettingsLegacyMigration.plan([
            (account: "openrouter_api_key", read: .value("k")),
            (account: "default_model", read: .unavailable(status: -128)),
        ])
        #expect(plan == .unavailable(status: -128))
    }

    @Test func nothingAtAllIsAnEmptyFirstRun() {
        #expect(SettingsLegacyMigration.plan([(account: "a", read: .absent)]) == .migrate(values: [:], delete: []))
    }
}

@Suite struct SettingsWriteGateTests {
    /// The destructive step: Settings closing wrote every field after a
    /// failed read. Sets AND deletes are refused until a read gets through.
    @Test func writesWaitForARead() {
        #expect(SettingsWriteGate.allows(.loading) == false)
        #expect(SettingsWriteGate.allows(.unavailable(status: -128)) == false)
        #expect(SettingsWriteGate.allows(.unavailable(status: -25308)) == false)
        #expect(SettingsWriteGate.allows(.available) == true)
    }

    @Test func anEmptyValueDeletesOnlyItsKey() {
        let stored = ["local_server_key": "secret", "default_model": "a/b"]
        #expect(SettingsWriteGate.applying("", for: "local_server_key", to: stored) == ["default_model": "a/b"])
        #expect(SettingsWriteGate.applying("c/d", for: "default_model", to: stored)
                == ["local_server_key": "secret", "default_model": "c/d"])
    }
}

@Suite struct SettingsReadRetryTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func theLaunchReadsOnce() {
        #expect(SettingsReadRetry.shouldRead(.launch, availability: .loading, isReading: false, lastAttemptEnded: nil, now: now))
        #expect(!SettingsReadRetry.shouldRead(.launch, availability: .loading, isReading: true, lastAttemptEnded: nil, now: now))
    }

    /// A prompt torn down by sleep, or one that could not be shown, is asked
    /// again by itself: on wake or unlock, and on coming back to Kleoth.
    @Test(arguments: [Int32(-60008), -25308, -25293, -34018])
    func aPassingFailureIsAskedAgainByItself(status: Int32) {
        let failed = SettingsAvailability.unavailable(status: status)
        #expect(SettingsReadRetry.shouldRead(.wake, availability: failed, isReading: false, lastAttemptEnded: now, now: now))
        #expect(SettingsReadRetry.shouldRead(.button, availability: failed, isReading: false, lastAttemptEnded: now, now: now))
        #expect(SettingsReadRetry.shouldRead(.becameActive, availability: failed, isReading: false,
                                              lastAttemptEnded: now.addingTimeInterval(-31), now: now))
    }

    /// The prompt closing makes Kleoth active again: no new prompt for
    /// `quietSeconds`.
    @Test func becomingActiveRightAfterAnAttemptWaits() {
        let failed = SettingsAvailability.unavailable(status: -25308)
        #expect(!SettingsReadRetry.shouldRead(.becameActive, availability: failed, isReading: false,
                                               lastAttemptEnded: now.addingTimeInterval(-2), now: now))
    }

    /// Deny was the user's answer (review item 7b): only Allow Access asks
    /// again — never a wake, an unlock or a click on Kleoth.
    @Test func afterADenyOnlyTheButtonAsksAgain() {
        let denied = SettingsAvailability.unavailable(status: -128)
        #expect(!SettingsReadRetry.shouldRead(.wake, availability: denied, isReading: false,
                                               lastAttemptEnded: now.addingTimeInterval(-3_600), now: now))
        #expect(!SettingsReadRetry.shouldRead(.becameActive, availability: denied, isReading: false,
                                               lastAttemptEnded: now.addingTimeInterval(-3_600), now: now))
        #expect(SettingsReadRetry.shouldRead(.button, availability: denied, isReading: false, lastAttemptEnded: now, now: now))
    }

    /// An item that can't be decoded stays so however often it is read
    /// (review item 7a): no read, not even from a button.
    @Test func anUndecodableItemIsNeverReadAgain() {
        let broken = SettingsAvailability.unavailable(status: SettingsKeychainStatus.decode)
        for trigger in [SettingsReadRetry.Trigger.button, .wake, .becameActive] {
            #expect(!SettingsReadRetry.shouldRead(trigger, availability: broken, isReading: false,
                                                   lastAttemptEnded: now.addingTimeInterval(-3_600), now: now))
        }
        #expect(!SettingsKeychainStatus.canAskAgain(SettingsKeychainStatus.decode))
        #expect(SettingsKeychainStatus.canAskAgain(-128))
    }

    @Test func neverWhileReadingOrOnceRead() {
        let failed = SettingsAvailability.unavailable(status: -128)
        for trigger in [SettingsReadRetry.Trigger.launch, .button, .wake, .becameActive] {
            #expect(!SettingsReadRetry.shouldRead(trigger, availability: failed, isReading: true, lastAttemptEnded: nil, now: now))
            #expect(!SettingsReadRetry.shouldRead(trigger, availability: .available, isReading: false, lastAttemptEnded: nil, now: now))
        }
    }
}

@Suite struct SettingsFirstRunTests {
    /// The old launch read a failed read as "never consented, never onboarded"
    /// and opened the welcome window, whose finish then saved over the item.
    @Test(arguments: [SettingsAvailability.loading, .unavailable(status: -128), .unavailable(status: -25308)])
    func nothingIsDecidedFromAFailedRead(availability: SettingsAvailability) {
        #expect(SettingsFirstRun.decide(availability: availability, storedConsent: nil, storedOnboarding: nil,
                                        simulating: false, acknowledgedThisSession: false) == nil)
        #expect(SettingsFirstRun.decide(availability: availability, storedConsent: nil, storedOnboarding: nil,
                                        simulating: true, acknowledgedThisSession: false) == nil)
    }

    @Test func aFreshInstallOnboards() {
        let run = SettingsFirstRun.decide(availability: .available, storedConsent: nil, storedOnboarding: nil,
                                          simulating: false, acknowledgedThisSession: false)
        #expect(run == SettingsFirstRun(consentAcknowledged: false, needsOnboarding: true, savesConsent: false))
    }

    @Test func anExistingUserDoesNot() {
        let run = SettingsFirstRun.decide(availability: .available, storedConsent: "true", storedOnboarding: nil,
                                          simulating: false, acknowledgedThisSession: false)
        #expect(run == SettingsFirstRun(consentAcknowledged: true, needsOnboarding: false, savesConsent: false))
    }

    @Test func simulatingReadsBothAsNotDone() {
        let run = SettingsFirstRun.decide(availability: .available, storedConsent: "true", storedOnboarding: "true",
                                          simulating: true, acknowledgedThisSession: false)
        #expect(run == SettingsFirstRun(consentAcknowledged: false, needsOnboarding: true, savesConsent: false))
    }

    /// Consent given in "Before you record" while the item could not be read
    /// counts, and is saved once a write can go through (never before).
    @Test func consentGivenWhileUnreadableIsSavedOnceReadable() {
        let run = SettingsFirstRun.decide(availability: .available, storedConsent: nil, storedOnboarding: "true",
                                          simulating: false, acknowledgedThisSession: true)
        #expect(run == SettingsFirstRun(consentAcknowledged: true, needsOnboarding: false, savesConsent: true))
        let stored = SettingsFirstRun.decide(availability: .available, storedConsent: "true", storedOnboarding: "true",
                                             simulating: false, acknowledgedThisSession: true)
        #expect(stored?.savesConsent == false)
    }
}

@Suite struct SettingsWithheldTests {
    /// While the item can't be read, nothing that starts on its own runs on
    /// config.json's word: the item may say off, and it wins.
    @Test func everyAutomaticFeatureIsOff() {
        let configured = Settings(
            outputDir: URL(fileURLWithPath: "/tmp/kleoth-config-folder", isDirectory: true),
            defaultModel: "a/b",
            autoTranscribe: true,
            dictationEnabled: true,
            meetingDetection: true,
            coverSettings: CoverSettings(engine: .codex),
            liveCheck: LiveCheckSettings(enabled: true, host: "devbox", project: "p"),
            personalContext: true,
            afterMeeting: AfterMeetingSettings(commandEnabled: true, commandPath: "/bin/true", notesEnabled: true,
                                               notesFolder: "/tmp", webhookEnabled: true,
                                               webhookURL: "https://example.invalid/hook")
        )
        let withheld = configured.withholdingStoredOptIns(outputDir: nil)
        #expect(withheld.autoTranscribe == false)
        #expect(withheld.dictationEnabled == false)
        #expect(withheld.meetingDetection == false)
        #expect(withheld.coverSettings.engine == nil)
        #expect(withheld.liveCheck.enabled == false)
        #expect(withheld.personalContext == false)
        #expect(withheld.afterMeeting == AfterMeetingSettings())
        #expect(withheld.outputDir.path == "/tmp/kleoth-config-folder")
        #expect(withheld.defaultModel == "a/b")
    }

    @Test func theLastSeenMeetingsFolderWins() {
        let configured = Settings(outputDir: URL(fileURLWithPath: "/tmp/a", isDirectory: true), defaultModel: "m")
        let lastSeen = URL(fileURLWithPath: "/tmp/b", isDirectory: true)
        #expect(configured.withholdingStoredOptIns(outputDir: lastSeen).outputDir == lastSeen)
    }
}

@Suite struct SettingsFormValuesTests {
    private let loaded = SettingsFormValues(
        elevenLabsKey: "eleven-stored", openRouterKey: "router-stored", outputDir: "/Users/x/Meetings",
        defaultModel: "a/b", localServerURL: "http://localhost:1234/v1", localServerKey: "local-stored",
        dictationModel: "c/d"
    )

    /// The destructive step: closing Settings wrote every field. An
    /// untouched window writes nothing.
    @Test func anUntouchedWindowWritesNothing() {
        #expect(SettingsFormValues.changedFields(loaded: loaded, current: loaded).isEmpty)
    }

    @Test func onlyTheChangedFieldsAreWritten() {
        var current = loaded
        current.openRouterKey = "router-new"
        current.localServerKey = ""
        #expect(SettingsFormValues.changedFields(loaded: loaded, current: current) == [.openRouterKey, .localServerKey])
    }

    @Test func anEditUndoneIsNoChange() {
        var current = loaded
        current.defaultModel = "x/y"
        current.defaultModel = "a/b"
        #expect(SettingsFormValues.changedFields(loaded: loaded, current: current).isEmpty)
    }

    /// Review item 2: Return (or Choose…) saved a field; editing it back to
    /// the value the window opened with must still be written on close —
    /// the baseline is what was last saved, not what the window opened with.
    @Test func aSubmittedFieldEditedBackIsWritten() {
        var current = loaded
        current.openRouterKey = "router-submitted"
        let baseline = SettingsFormValues.submitted(.openRouterKey, current: current, baseline: loaded)
        current.openRouterKey = "router-stored"
        #expect(SettingsFormValues.changedFields(loaded: baseline, current: current) == [.openRouterKey])
    }

    @Test func aSubmittedFieldLeftAsIsIsNotWrittenAgain() {
        var current = loaded
        current.outputDir = "/Users/x/Other"
        current.localServerURL = "http://localhost:9999/v1"
        let baseline = SettingsFormValues.submitted(.outputDir, current: current, baseline: loaded)
        // The other field was typed but not submitted: still written on close.
        #expect(SettingsFormValues.changedFields(loaded: baseline, current: current) == [.localServerURL])
        #expect(SettingsFormValues.submitted(.outputDir, current: current, baseline: nil) == nil)
    }

    /// A window that never loaded the user's values (they could not be read)
    /// has nothing of theirs to save, whatever its fields hold.
    @Test func nothingLoadedWritesNothing() {
        let defaults = SettingsFormValues(outputDir: "/Users/x/Kleoth", defaultModel: "z/default")
        #expect(SettingsFormValues.changedFields(loaded: nil, current: defaults).isEmpty)
    }

    @Test func aSecondCommitAfterASheetSaveWritesNothing() {
        let opened = SettingsFormValues(outputDir: "/tmp/invented")
        var now = opened; now.elevenLabsKey = "invented-key"; now.openRouterKey = "typed"
        let sheet = SettingsFormValues.commit([.elevenLabsKey], current: now, baseline: opened)
        #expect(sheet.write == [.elevenLabsKey])
        let page = SettingsFormValues.commit(current: now, baseline: sheet.baseline)
        #expect(page.write == [.openRouterKey])                 // typed, not saved yet
        #expect(SettingsFormValues.commit(current: now, baseline: page.baseline).write.isEmpty)
        now.elevenLabsKey = ""
        #expect(SettingsFormValues.commit(current: now, baseline: page.baseline).write == [.elevenLabsKey])
        let unread = SettingsFormValues.commit(current: now, baseline: nil)
        #expect(unread.write.isEmpty)
        #expect(unread.baseline == nil)                         // still nothing to compare with
    }

    @Test func aModelOfTheOldAIIsNotWrittenForTheNewOne() {
        var opened = SettingsFormValues(); opened.summaryModel = .init(owner: "claude-code", text: "sonnet")
        var now = opened; now.summaryModel.owner = "codex"
        let switched = SettingsFormValues.commit(current: now, baseline: opened)
        #expect(switched.write.isEmpty)
        now.summaryModel.text = "gpt-x"
        #expect(SettingsFormValues.commit(current: now, baseline: switched.baseline).write == [.summaryModel])

        // The new AI's own model, filled in by the page, is no edit either.
        let filled = SettingsFormValues.commit(current: now, baseline: opened)
        #expect(filled.write.isEmpty)
        #expect(filled.baseline?.summaryModel == now.summaryModel)
    }

    /// Saving another field leaves the model for the next commit, whoever it belongs to.
    @Test func aModelNotAskedForKeepsItsBaseline() {
        var opened = SettingsFormValues(); opened.coverModel = .init(owner: "openrouter", text: "a/b")
        var now = opened; now.coverModel.text = "c/d"; now.userName = "Dana"
        let name = SettingsFormValues.commit([.userName], current: now, baseline: opened)
        #expect(name.write == [.userName])
        #expect(name.baseline?.coverModel == opened.coverModel)
        #expect(SettingsFormValues.commit(current: now, baseline: name.baseline).write == [.coverModel])
    }

    @Test func aNewNameIsOneChangedField() {
        var now = loaded; now.userName = "Dana"
        #expect(SettingsFormValues.changedFields(loaded: loaded, current: now) == [.userName])
        #expect(SettingsFormValues.commit(current: now, baseline: loaded).write == [.userName])
    }

    /// Models are stored trimmed, so a stray space is no edit.
    @Test func aModelThatDiffersOnlyBySpacesIsNoChange() {
        var opened = SettingsFormValues(); opened.cleanUpModel = .init(owner: "local", text: "qwen3")
        var now = opened; now.cleanUpModel.text = " qwen3 "
        #expect(SettingsFormValues.commit(current: now, baseline: opened).write.isEmpty)
        now.cleanUpModel.text = ""
        #expect(SettingsFormValues.commit(current: now, baseline: opened).write == [.cleanUpModel])
    }
}

@Suite struct SettingsModelMapMergeTests {
    /// `updateProviderModel` wrote the whole map held in memory: one model
    /// set after a failed read replaced every stored model.
    @Test func oneProviderModelIsMergedIntoTheStoredMap() {
        let stored = #"{"claude-code":{"summary":"opus"},"local":{"dictation":"qwen3"}}"#
        let json = ProviderSettings.modelsJSON(stored: stored, nothingStored: [:],
                                               settingModel: "gpt-x", for: .summary, on: .codex)
        let models = ProviderSettings.parseModels(json)
        #expect(models[.claudeCode]?[.summary] == "opus")
        #expect(models[.localServer]?[.dictation] == "qwen3")
        #expect(models[.codex]?[.summary] == "gpt-x")
    }

    @Test func theStoredMapWinsOverWhatWasInMemory() {
        let stored = #"{"local":{"summary":"stored-model"}}"#
        let json = ProviderSettings.modelsJSON(stored: stored, nothingStored: [.localServer: [.summary: "config-model"]],
                                               settingModel: "haiku", for: .dictation, on: .claudeCode)
        let models = ProviderSettings.parseModels(json)
        #expect(models[.localServer]?[.summary] == "stored-model")
        #expect(models[.claudeCode]?[.dictation] == "haiku")
    }

    @Test func nothingStoredStartsFromConfig() {
        let json = ProviderSettings.modelsJSON(stored: nil, nothingStored: [.localServer: [.summary: "config-model"]],
                                               settingModel: "haiku", for: .dictation, on: .claudeCode)
        let models = ProviderSettings.parseModels(json)
        #expect(models[.localServer]?[.summary] == "config-model")
        #expect(models[.claudeCode]?[.dictation] == "haiku")
    }

    @Test func clearingOneModelKeepsTheRest() {
        let stored = #"{"claude-code":{"summary":"opus","dictation":"haiku"}}"#
        let json = ProviderSettings.modelsJSON(stored: stored, nothingStored: [:],
                                               settingModel: "", for: .summary, on: .claudeCode)
        #expect(ProviderSettings.parseModels(json) == [.claudeCode: [.dictation: "haiku"]])
    }

    @Test func oneCoverModelIsMergedIntoTheStoredMap() {
        let stored = #"{"local":"x/other-model"}"#
        let json = CoverSettings.modelsJSON(stored: stored, nothingStored: [:],
                                            settingModel: "google/another-image", for: .openRouter)
        let models = CoverSettings.parseModels(json)
        #expect(models[.localServer] == "x/other-model")
        #expect(models[.openRouter] == "google/another-image")
    }

    @Test func theStoredCoverMapWinsOverWhatWasInMemory() {
        let stored = #"{"local":"x/stored"}"#
        let json = CoverSettings.modelsJSON(stored: stored, nothingStored: [.localServer: "x/config"],
                                            settingModel: "google/another-image", for: .openRouter)
        #expect(CoverSettings.parseModels(json)[.localServer] == "x/stored")
    }
}
