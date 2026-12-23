import AppKit
import KleothCapture
import KleothCore
import SwiftUI

/// The `settings` pictures (`make-app-demos.sh`, `KLEOTH_DEMO_SCRIPT=settings`):
/// every page in five states, then the window's own states, light then dark.
/// Names, hosts and keys are invented.
extension DemoDirector {
    /// What only a real sheet can show, on a window out of sight: a request for
    /// a page waits while it is open, whichever way it ends, Kleoth can quit, and
    /// its buttons write what they should. The sheets get what the Settings
    /// window has, from the view that opens them.
    private func checkSheets(_ recording: RecordingController, _ dictation: DictationController) async {
        let routing = SettingsRouting.shared
        let flags = SheetFlags()
        func failed(_ message: String) {
            Self.report("settings failed: \(message)")
            exit(1)
        }
        func wait(for met: () -> Bool) async -> Bool {
            for _ in 0..<40 where !met() { try? await Task.sleep(for: .milliseconds(100)) }
            return met()
        }
        /// A window with `sheet` open.
        func open(_ sheet: some View, _ name: String, holdsPage: Bool = true) async -> NSWindow {
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 780, height: 560), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            flags.page = true
            window.contentView = NSHostingView(rootView: SheetHost(flags: flags, sheet: AnyView(sheet))
                .environmentObject(recording).environmentObject(dictation).environmentObject(LiveCheckController.sharedInstance())
                .environmentObject(AfterMeetingController.sharedInstance()))
            window.orderBack(nil)
            flags.sheet = true
            if await !wait(for: { window.attachedSheet != nil && routing.sheetIsOpen == holdsPage }) {
                failed("the \(name) sheet did not open, or a page request does not wait for it")
            }
            window.attachedSheet?.alphaValue = 0
            // macOS 26 crashes when the page goes away while its sheet is still opening.
            try? await Task.sleep(for: .milliseconds(700))
            return window
        }
        func close(_ window: NSWindow) {
            flags.sheet = false
            window.close()
            window.contentView = nil
        }

        func press(_ key: String, in window: NSWindow) {
            guard let sheet = window.attachedSheet, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53) else { return }
            _ = sheet.performKeyEquivalent(with: event)
        }

        let sheets: [(String, AnyView)] = [
            ("agent", AnyView(AgentSheet(.checkThat, turningOn: true))), ("agent of the automation", AnyView(AgentSheet(.automation, turningOn: true))),
            ("webhook", AnyView(WebhookSheet(turningOn: true))), ("command", AnyView(CommandSheet(turningOn: true))),
            ("prompt", AnyView(PromptSheet(turningOn: true))), ("key", AnyView(ElevenLabsKeySheet(turnOn: { _ in }))),
        ]
        for (name, sheet) in sheets {
            for end in ["closed", "window closed", "page gone"] {
                let window = await open(sheet, name)
                routing.go(to: .general)
                let request = routing.request
                if routing.pending != nil { failed("\(name): a request was followed while the sheet was open") }
                if window.attachedSheet?.preventsApplicationTerminationWhenModal != false { failed("\(name): the sheet keeps Kleoth from quitting") }
                switch end {
                case "closed": flags.sheet = false
                case "window closed": window.close()
                default: flags.page = false
                }
                if await !wait(for: { routing.pending == request && window.attachedSheet == nil }) {
                    failed("\(name), \(end): the request still waits")
                }
                if let request { routing.markHandled(request) }
                close(window)
            }
        }

        // The buttons: Esc is Cancel, Return is Save or Turn On.
        let stored = WebhookDraft(AfterMeetingSettings(webhookURL: "https://hooks.example.test/a", webhookSecret: "invented"))
        let new = "https://hooks.example.test/b"
        let change = [SettingsChange(key: AfterMeetingSettings.Key.webhookURL, value: new)]
        let cases: [(name: String, turningOn: Bool, url: String?, key: String, writes: [SettingsChange]?, closes: Bool)] = [
            ("Cancel after typing", false, new, "\u{1b}", nil, true),
            ("Cancel instead of Turn On", true, new, "\u{1b}", nil, true),
            ("Save", false, new, "\r", change, true),
            ("Save without a change", false, nil, "\r", nil, true),
            ("Turn On with what is stored", true, nil, "\r", [], true),
            ("Turn On after typing", true, new, "\r", change, true),
            ("Turn On with a problem", true, "http://hooks.example.test/b", "\r", nil, false),
        ]
        for test in cases {
            var state = SettingsSheetState(stored, turningOn: test.turningOn)
            if let url = test.url { state.draft.url = url }
            var written: [SettingsChange]?
            let window = await open(WebhookForm(state: state) { written = $0 }, test.name)
            press(test.key, in: window)
            let closed = await wait(for: { window.attachedSheet == nil })
            if closed != test.closes { failed("\(test.name): the sheet \(closed ? "closed" : "stays open")") }
            if written != test.writes { failed("\(test.name): it did not write what it should") }
            close(window)
        }
        for (key, expected) in [("\u{1b}", nil), ("\r", "invented")] as [(String, String?)] {
            var given: String?
            let window = await open(ElevenLabsKeySheet(key: " invented\n") { given = $0 }, "key")
            press(key, in: window)
            if await !wait(for: { window.attachedSheet == nil }) || given != expected { failed("the key sheet gave the wrong key") }
            close(window)
        }

        // The list: opening it writes nothing, here over a file that can't be read.
        let file = DemoMode.outputDir.appendingPathComponent("dictionary.json")
        let before = try? Data(contentsOf: file)
        let unreadable = Data("not a list".utf8)
        try? unreadable.write(to: file)
        let text = Binding(get: { flags.text }, set: { flags.text = $0 })
        let window = await open(SpellingsSheet(text: text, readers: []), "spellings", holdsPage: false)
        flags.text = "Loaded late"
        try? await Task.sleep(for: .seconds(1))
        if (try? Data(contentsOf: file)) != unreadable { failed("the list was written without typing") }
        guard let editor = window.attachedSheet?.contentView.flatMap(Self.textView) else { return failed("the list has no editor") }
        editor.insertText("Northwind", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        press("\u{1b}", in: window)
        if AppConfig.dictionaryStore.load() != ["Northwind"] { failed("Done did not save the list") }
        close(window)
        try? FileManager.default.removeItem(at: file)
        try? before?.write(to: file)
    }

    private static func textView(in view: NSView) -> NSTextView? {
        view as? NSTextView ?? view.subviews.lazy.compactMap(textView).first
    }

    func settingsScript(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController
    ) async {
        let live = LiveCheckController.sharedInstance()
        let after = AfterMeetingController.sharedInstance()
        let detection = MeetingDetectionController.sharedInstance()
        let access = SettingsAccess.shared
        guard let covers = CoverController.shared else { return }
        await checkSheets(recording, dictation)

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

            // The sheets, each at its own size.
            func sheet(_ content: some View, _ caption: String) async {
                let whole = content.environmentObject(recording).environmentObject(dictation).environmentObject(live)
                let size = NSHostingView(rootView: whole.environmentObject(after)).fittingSize
                await still(whole, size, "\(look) · sheet, \(caption)", appearance, wait: 0.5, keyWindow: true)
            }
            for (state, name) in [(SettingsState.off(folder: DemoMode.outputDir), "empty"), (.on(folder: DemoMode.outputDir), "filled")] {
                show(state)
                let isEmpty = name == "empty"
                for (place, title) in [(AgentDraft.Place.checkThat, "agent, Check that"), (.automation, "agent, automation")] {
                    await sheet(AgentSheet(place, turningOn: isEmpty), "\(title), \(name)")
                }
                await sheet(WebhookSheet(turningOn: isEmpty), "webhook, \(name)")
                await sheet(CommandSheet(turningOn: isEmpty), "command, \(name)")
                await sheet(PromptSheet(turningOn: isEmpty), "prompt, \(name)")
                await sheet(ElevenLabsKeySheet(key: isEmpty ? "" : "invented-key", turnOn: { _ in }), "key, \(name)")
                await sheet(SpellingsSheet(text: .constant(isEmpty ? "" : "Northwind\nInes Falk\nfog signal"),
                                           readers: isEmpty ? [.notSetUp] : [.named(.codex), .named(.claudeCode)]), "spellings, \(name)")
            }
            func wrong<Draft>(_ loaded: Draft, turningOn: Bool = false, _ type: (inout Draft) -> Void) -> SettingsSheetState<Draft> {
                var state = SettingsSheetState(loaded, turningOn: turningOn)
                type(&state.draft)
                return state
            }
            let (settings, none) = (live.settings, AfterMeetingSettings())
            await sheet(AgentForm(state: wrong(AgentDraft(.checkThat, liveCheck: settings, afterMeeting: none)) { $0.host = "dev box" },
                                  background: true, showsMore: true, save: { _ in }), "agent, Check that, a problem and More")
            await sheet(AgentForm(state: wrong(AgentDraft(.automation, liveCheck: LiveCheckSettings(), afterMeeting: none), turningOn: true) { $0.host = "devbox" },
                                  background: true, save: { _ in }), "agent, automation, a problem")
            await sheet(WebhookForm(state: wrong(WebhookDraft(none), turningOn: true) { $0.url = "http://hooks.example.test/kleoth" }, save: { _ in }),
                        "webhook, a problem")
            await sheet(CommandForm(state: wrong(CommandDraft(none), turningOn: true) { $0.path = "/tmp/no-such-script.sh" }, save: { _ in }), "command, a problem")
            await sheet(PromptForm(state: wrong(PromptDraft(none), turningOn: true) { $0.name = "Risks" }, ai: .named(.claudeCode), save: { _ in }), "prompt, a problem")
            SettingsRouting.shared.sheetIsOpen = false    // a picture never ends as a sheet does
        }
    }
}

@MainActor
private final class SheetFlags: ObservableObject {
    @Published var sheet = false
    @Published var page = true
    @Published var text = ""
}

/// A page that opens `sheet`, as a Settings page does.
private struct SheetHost: View {
    @ObservedObject var flags: SheetFlags
    let sheet: AnyView

    var body: some View {
        ZStack {
            if flags.page { Color.clear.sheet(isPresented: $flags.sheet) { sheet } }
        }
        .frame(width: 780, height: 560)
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
