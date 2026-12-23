import AppKit
import KleothCapture
import KleothCore
import SwiftUI

/// The `settings` pictures (`make-app-demos.sh`, `KLEOTH_DEMO_SCRIPT=settings`):
/// every page in five states, then the window's own states, light then dark.
/// Names, hosts and keys are invented.
extension DemoDirector {
    func settingsScript(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController
    ) async {
        let live = LiveCheckController.sharedInstance()
        let after = AfterMeetingController.sharedInstance()
        let detection = MeetingDetectionController.sharedInstance()
        let access = SettingsAccess.shared
        guard let covers = CoverController.shared else { return }

        func show(_ state: SettingsState) {
            recording.userName = state.userName
            recording.showInDemo(settings: state.settings, credentials: state.credentials, providerStatus: state.status,
                                 calendar: state.isAllowed, microphone: state.isAllowed.map { $0 ? .authorized : .denied })
            dictation.showInDemo(settings: state.settings, isTrusted: state.isAllowed == true)
            detection.showInDemo(isEnabled: state.settings.meetingDetection, ignored: state.settings.meetingDetectionIgnored,
                                 unavailableReason: state.detectionProblem)
            AIAppsController.shared.showInDemo(states: state.apps, notes: state.appNotes)
            live.showInDemo(settings: state.settings.liveCheck, hasKey: recording.hasElevenLabsKey, testResult: state.agentTest)
            after.showInDemo(settings: state.settings.afterMeeting, liveCheck: state.settings.liveCheck,
                             remindersAccess: state.isAllowed.map { $0 ? .granted : .refused } ?? .notAsked,
                             reminderLists: state.reminderLists, lastResults: state.lastResults, testResult: state.commandTest)
            screen.showInDemo(permission: state.isAllowed.map { $0 ? .granted : .deniedOrStale } ?? .notDetermined)
        }

        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            func draw<Content: View>(
                _ content: Content, _ height: CGFloat, _ caption: String, grows: ((CGFloat) -> Content)? = nil
            ) async {
                func inApp(_ content: Content) -> some View {
                    content
                        .environmentObject(recording).environmentObject(dictation).environmentObject(screen).environmentObject(covers)
                        .environmentObject(UpdaterController.sharedInstance())
                        .environmentObject(detection).environmentObject(live)
                }
                await still(inApp(content), CGSize(width: 780, height: height), "\(look) · \(caption)", appearance,
                            wait: 0.8, keyWindow: true, grows: grows.map { build in { inApp(build($0)) } })
            }
            func open(_ page: SettingsPage) {
                UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.storageKey)
            }

            for state in SettingsState.all(folder: DemoMode.outputDir) {
                show(state)
                for page in SettingsPage.allCases {
                    open(page)
                    await draw(SettingsView(height: 900), 900, "\(state.name), \(page.title)", grows: { SettingsView(height: $0) })
                }
            }

            // The window itself.
            show(.on(folder: DemoMode.outputDir))
            open(.meetings)
            for height in [CGFloat(560), 900] {
                await draw(SettingsView(height: height), height, "window \(Int(height)) high")
            }
            access.writeFailed(status: SettingsKeychainStatus.interactionNotAllowed)
            await draw(SettingsView(), 560, "a change not saved")
            access.writeRecovered()
            for (availability, name) in [
                (SettingsAvailability.loading, "loading"),
                (.unavailable(status: SettingsKeychainStatus.userCanceled), "denied"),
                (.unavailable(status: SettingsKeychainStatus.decode), "broken"),
            ] {
                await draw(SettingsUnavailableContent(availability: availability, isReading: availability == .loading, retry: {}),
                           560, "unreadable settings, \(name)")
            }
        }
    }
}

/// Everything Settings shows, in one state.
private struct SettingsState {
    var name: String
    var settings: KleothCore.Settings
    var credentials = Credentials()
    var status: ProviderStatus
    var userName = ""
    /// Every permission: allowed, refused, or (nil) never asked.
    var isAllowed: Bool?
    var detectionProblem: String?
    var apps: [AIApp: AIAppConnection] = Dictionary(uniqueKeysWithValues: AIApp.allCases.map { ($0, .notConnected) })
    var appNotes: [AIApp: AIAppsController.Note] = [:]
    var agentTest: LiveCheckController.TestResult?
    var commandTest: AfterMeetingController.TestResult?
    var reminderLists: [AfterMeetingController.ReminderList] = []
    var lastResults: [AfterMeetingAction: AfterMeetingScan.LastResult] = [:]

    static func all(folder: URL) -> [SettingsState] {
        [
            off(folder: folder), on(folder: folder), lacking(folder: folder),
            localServer("this Mac", "http://localhost:11434/v1", folder: folder),
            localServer("elsewhere", "http://gpu-box.example.test:11434/v1", folder: folder),
        ]
    }

    /// A new install: nothing on, no key, no AI, nothing asked.
    static func off(folder: URL) -> SettingsState {
        SettingsState(name: "off", settings: .init(outputDir: folder, defaultModel: ModelCatalog.defaultModel),
                      status: status(summary: .failure(.noProvider), dictation: .failure(.noProvider)))
    }

    /// Everything on with its values and allowed.
    static func on(folder: URL) -> SettingsState {
        var settings = switchedOn(folder: folder)
        settings.providerSettings.pick = .claudeCode
        settings.meetingDetectionIgnored = ["browser:com.example.browser": "Example Browser"]
        settings.liveCheck.host = "devbox"
        settings.liveCheck.project = "0f3c1a52-invented"
        settings.liveCheck.contextFile = "~/notes/lighthouse.md"
        settings.liveCheck.windowSeconds = 180
        settings.liveCheck.prepare = true
        settings.liveCheck.backgroundTranscription = true
        settings.afterMeeting.notesFolder = "~/Notes/Meetings"
        settings.afterMeeting.notesTranscript = true
        settings.afterMeeting.remindersList = "list-1"
        settings.afterMeeting.webhookURL = "https://hooks.example.test/kleoth"
        settings.afterMeeting.webhookSecret = "invented-secret"
        settings.afterMeeting.promptName = AfterMeetingPromptPreset.followUp.title
        settings.afterMeeting.promptText = AfterMeetingPromptPreset.followUp.text
        settings.afterMeeting.agentInstructions = "File the decisions in the wiki."
        settings.afterMeeting.commandPath = "/usr/bin/true"

        var state = SettingsState(name: "on", settings: settings, status: status(
            summary: .success(.init(provider: .claudeCode, model: "sonnet", fellThroughFrom: nil)),
            dictation: .success(.init(provider: .claudeCode, model: "haiku", fellThroughFrom: nil)),
            [.claudeCode: .available(detail: "Claude Code 2.1.0 · signed in"), .openRouter: .available(detail: "API key set")]))
        state.credentials.elevenLabsKey = "invented-key"
        state.credentials.openRouterKey = "invented-key"
        state.userName = "Dana"
        state.isAllowed = true
        state.apps[.claudeCode] = .connected
        state.apps[.cursor] = .connected
        state.apps[.codex] = .notInstalled
        state.appNotes[.cursor] = .init(text: AIApp.cursor.afterConnecting, failed: false)
        state.agentTest = .passed("Reached t3 on devbox and found the project in 2.4 s.")
        state.commandTest = .done("Exit 0")
        state.reminderLists = [.init(id: "list-1", title: "Work")]
        let time = Date(timeIntervalSince1970: 1_767_607_200)    // 5 January 2026
        func result(_ entry: AfterMeetingEntry.State, detail: String? = nil, error: String? = nil) -> AfterMeetingScan.LastResult {
            .init(directory: folder.appendingPathComponent("meeting-2026-01-05-100000", isDirectory: true),
                  entry: AfterMeetingEntry(state: entry, trigger: .automatic, attempts: 1, queuedAt: time, lastAttemptAt: time,
                                           finishedAt: time, lastError: error, detail: detail))
        }
        state.lastResults = [
            .notes: result(.done, detail: "2026-01-05 Lighthouse relaunch.md"),
            .reminders: result(.done, detail: "2 reminders added"),
            .webhook: result(.failed, error: "HTTP 404"),
            .prompt: result(.done, detail: "Written"),
            .agent: result(.done, detail: "Sent"),
            .command: result(.done, detail: "Exit 0"),
        ]
        return state
    }

    /// Every switch on without its value: no key, signed out, everything refused.
    static func lacking(folder: URL) -> SettingsState {
        var settings = switchedOn(folder: folder)
        settings.providerSettings.pick = .codex
        var state = SettingsState(name: "lacking", settings: settings, status: status(
            summary: .failure(.notSignedIn(tool: "Codex")), dictation: .failure(.noProvider),
            [.codex: .unavailable(reason: "Not signed in")]))
        state.isAllowed = false
        state.detectionProblem = "Call detection isn't available: -50"
        state.apps[.claudeCode] = .otherLaunch(command: "/Applications/Old/Kleoth.app/Contents/Helpers/kleoth")
        state.apps[.cursor] = .unreadable("Its settings file isn't JSON.")
        return state
    }

    /// Everything on, written by a local server on this Mac or another one.
    static func localServer(_ name: String, _ url: String, folder: URL) -> SettingsState {
        var state = on(folder: folder)
        state.name = name
        let url = URL(string: url)!
        let models = ["qwen3:14b", "x/flux2-klein"]
        state.settings.providerSettings.pick = .localServer
        state.settings.providerSettings.localServerURL = url
        state.settings.providerSettings.models = [.localServer: [.summary: models[0], .dictation: models[0]]]
        state.settings.coverSettings.engine = .localServer
        let selection = ProviderFactory.Selection(provider: .localServer, model: models[0], fellThroughFrom: nil)
        state.status = status(summary: .success(selection), dictation: .success(selection), [
            .localServer: .available(detail: "\(ProviderDetector.hostLabel(url)) · 2 models", models: models),
            .openRouter: .available(detail: "API key set"),
        ])
        return state
    }

    private static func switchedOn(folder: URL) -> KleothCore.Settings {
        KleothCore.Settings(
            outputDir: folder, defaultModel: ModelCatalog.defaultModel, transcriptionLanguage: "de", autoTranscribe: true,
            dictationEnabled: true, dictationPolishAlways: true, meetingDetection: true,
            coverSettings: CoverSettings(engine: .openRouter), liveCheck: LiveCheckSettings(enabled: true), personalContext: true,
            afterMeeting: AfterMeetingSettings(commandEnabled: true, remindersEnabled: true, notesEnabled: true,
                                               webhookEnabled: true, promptEnabled: true, agentEnabled: true))
    }

    private static func status(
        summary: Result<ProviderFactory.Selection, ProviderError>, dictation: Result<ProviderFactory.Selection, ProviderError>,
        _ known: ProviderSnapshot = [:]
    ) -> ProviderStatus {
        let missing: ProviderSnapshot = [
            .openRouter: .unavailable(reason: "No API key"), .localServer: .unavailable(reason: "Not running"),
            .claudeCode: .unavailable(reason: "Not installed"), .codex: .unavailable(reason: "Not installed"),
            .appleOnDevice: .unavailable(reason: "Needs macOS 26"),
        ]
        return ProviderStatus(snapshot: missing.merging(known) { $1 }, summary: summary, dictation: dictation)
    }
}
