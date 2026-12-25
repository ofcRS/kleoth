import AppKit
import KleothCapture
import KleothCore
import SwiftUI
import Vision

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
            AppConfig.demoCoverFacts = (state.status.snapshot, state.settings)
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

        func whole(_ content: SettingsView) -> AnyView {
            AnyView(content
                .environmentObject(recording).environmentObject(dictation).environmentObject(screen).environmentObject(covers)
                .environmentObject(UpdaterController.sharedInstance()).environmentObject(detection)
                .environmentObject(live).environmentObject(after))
        }
        await checkPages(show: show, inApp: whole)
        await checkSavedValues(show: show, inApp: whole)
        await checkSheets(show: { show($0 ? .on(folder: DemoMode.outputDir) : .off(folder: DemoMode.outputDir)) }, inApp: whole)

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

            for state in SettingsState.coverEngines(folder: DemoMode.outputDir) {
                show(state)
                open(.summaries)
                await draw(SettingsView(height: 900), 900, "covers, \(state.name)", grows: { SettingsView(height: $0) })
            }

            // The prompt's text is there, the AI isn't.
            show(.promptWithoutAI(folder: DemoMode.outputDir))
            open(.automations)
            await draw(SettingsView(height: 900), 900, "prompt without an AI, Automations", grows: { SettingsView(height: $0) })

            // The local server draws the covers only: its address is there too.
            show(.coversOnServer(folder: DemoMode.outputDir))
            for page in [SettingsPage.overview, .aiAndKeys] {
                open(page)
                await draw(SettingsView(height: 900), 900, "covers by a local server, \(page.title)", grows: { SettingsView(height: $0) })
            }
            // Usage is fetched, so never on a demo launch, and the end of a popover shows only on screen.
            show(.on(folder: DemoMode.outputDir))
            var prompt = AfterMeetingPrompt.tally(meetingDirs: [], since: Date())
            prompt.answers = 1
            prompt.cost = 0.02
            await draw(Form {
                SettingsAIAndKeysPage(
                    aiProvider: .constant("claude-code"), localServerURL: .constant(""), localServerKey: .constant(""),
                    elevenLabsKey: .constant("invented-key"), openRouterKey: .constant("invented-key"),
                    usage: SettingsUsage(
                        elevenLabs: .init(characterCount: 17_231, characterLimit: 100_000, tier: "creator", nextCharacterCountResetUnix: 1_767_607_200),
                        openRouter: .init(totalCredits: 20, totalUsage: 7.66), error: "OpenRouter: HTTP 503",
                        covers: .init(covers: 3, cost: 0.12), prompt: prompt),
                    refreshUsage: {}, save: { _ in })
            }.formStyle(.grouped), 1240, "AI and Keys, usage")
            await still(SettingsAIAppsHelp().padding(), CGSize(width: 300, height: 330), "\(look) · AI apps, the end of How this works", appearance)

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
            let block = PersonalContextPrompt.block(PersonalContextInputs(
                profile: "I lead the invented Northwind project.\nWrite short summaries.",
                people: [PersonalContextPerson(name: "Ines Falk", earlierMeetings: 3, notes: "Runs the fog signal work.")]))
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
                await sheet(PersonalContextPreviewSheet(block: isEmpty ? nil : block), "personal context, \(name)")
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
        }
    }
}

// MARK: - What pages say

extension DemoDirector {
    /// `text` as Vision reads it: a capital I and a small l look the same to it.
    static func asRead(_ text: String) -> String { text.replacing("’", with: "'").replacing("I", with: "l") }

    /// The lines of text drawn in `view`, with their places.
    static func words(in view: NSView) -> [(text: String, box: CGRect)] {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: rep)
        // A sheet's own background isn't in it: black text on nothing.
        if view.window?.sheetParent != nil, let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                CGRect(origin: .zero, size: rep.size).fill(using: .destinationOver)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = rep.cgImage else { return [] }
        // In parts that overlap: a tall picture is read badly.
        let (width, height, part) = (CGFloat(image.width), CGFloat(image.height), CGFloat(image.width))
        return stride(from: 0, to: height, by: part * 0.9).flatMap { top -> [(text: String, box: CGRect)] in
            let area = CGRect(x: 0, y: top, width: width, height: min(part, height - top))
            guard let piece = image.cropping(to: area) else { return [] }
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: piece).perform([request])
            return (request.results ?? []).compactMap { found in
                var box = found.boundingBox
                box.origin.y = (height - area.maxY + box.minY * area.height) / height
                box.size.height *= area.height / height
                return found.topCandidates(1).first.map { (asRead($0.string), box) }
            }
        }
    }

    /// What a page must and must never say in a state, read off its picture:
    /// a wrong word fails the script instead of waiting for someone to see it.
    private func checkPages(show: (SettingsState) -> Void, inApp: (SettingsView) -> AnyView) async {
        let folder = DemoMode.outputDir
        func read(_ text: String) -> String { Self.asRead(text) }
        func lines(_ page: SettingsPage, _ state: SettingsState) async -> [(text: String, box: CGRect)] {
            show(state)
            UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.storageKey)
            let size = CGSize(width: 780, height: 1300)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            defer { window.contentView = nil }
            let host = NSHostingView(rootView: inApp(SettingsView(height: size.height)).background(Color(nsColor: .windowBackgroundColor)))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(800))
            return Self.words(in: host)
        }
        /// `shown` stands in the row titled `row`, or anywhere on the page; `hidden` doesn't.
        func expect(_ page: SettingsPage, _ state: SettingsState, _ rows: [(row: String?, shown: [String], hidden: [String])]) async {
            let lines = await lines(page, state)
            for (row, shown, hidden) in rows {
                // Right of the sidebar, which has words of its own.
                let title = lines.first { $0.box.minX > 0.27 && $0.text == row.map(read) }
                let text = lines.filter { line in row == nil || title.map { abs($0.box.midY - line.box.midY) < 0.006 } == true }
                    .map(\.text).joined(separator: " | ")
                for (word, isShown) in shown.map({ ($0, true) }) + hidden.map({ ($0, false) }) where text.contains(read(word)) != isShown {
                    Self.report("settings failed: \(state.name), \(page.title), \(row ?? "the page"): \(isShown ? "no " : "")“\(word)” (read: \(text))")
                    exit(1)
                }
            }
        }

        let (off, on, lacking, onServer) = (SettingsState.off(folder: folder), SettingsState.on(folder: folder),
                                            SettingsState.lacking(folder: folder), SettingsState.coversOnServer(folder: folder))
        await expect(.overview, on, [("Cover", ["Ready", "Open"], []), ("Your AI apps", ["Claude Code, Cursor"], [])])
        await expect(.overview, onServer, [("Cover", ["Not running", "Set Up"], ["Ready"])])
        await expect(.overview, lacking, [("Webhook", ["Needs a webhook URL"], []), ("Microphone", ["Not allowed", "Set Up"], [])])

        // The server's address belongs to whatever uses the server; a key is only ever dots.
        let keys = [on.credentials.elevenLabsKey, on.credentials.openRouterKey].compactMap { $0 }
        await expect(.aiAndKeys, on, [(nil, ["ElevenLabs API key"], ["Server URL"] + keys)])
        await expect(.aiAndKeys, onServer, [(nil, ["Server URL", "Server key"], keys)])

        // macOS never says whether call audio is allowed.
        let callAudio: (String?, [String], [String]) = ("Call audio", ["Allow", "Open System Settings"], ["Allowed", "Not allowed"])
        let others = ["Microphone", "Accessibility", "Screen Recording", "Calendar", "Reminders"]
        await expect(.permissions, on, others.map { ($0, ["Allowed"], ["Allow…", "Allow..."]) } + [callAudio, (nil, ["macOS doesn't say whether it's allowed."], [])])
        await expect(.permissions, off, [("Calendar", ["Not allowed"], ["Open System Settings"]), callAudio])
        await expect(.permissions, lacking, [("Calendar", ["Not allowed", "Open System Settings"], []), callAudio])
    }
}

/// Everything Settings shows, in one state.
struct SettingsState {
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
        func result(
            _ entry: AfterMeetingEntry.State, in meeting: String = "meeting-2026-01-05-100000", detail: String? = nil, error: String? = nil
        ) -> AfterMeetingScan.LastResult {
            .init(directory: folder.appendingPathComponent(meeting, isDirectory: true),
                  entry: AfterMeetingEntry(state: entry, trigger: .automatic, attempts: 1, queuedAt: time, lastAttemptAt: time,
                                           finishedAt: time, lastError: error, detail: detail))
        }
        state.lastResults = [
            .notes: result(.done, detail: "2026-01-05 Lighthouse relaunch.md"),
            .reminders: result(.done, detail: "2 reminders added"),
            .webhook: result(.failed, in: "meeting-2026-01-02-100000", error: "HTTP 404"),    // a meeting that is gone
            .prompt: result(.done, detail: "Written"),
            .agent: result(.done, detail: "Sent"),
            .command: result(.done, detail: "Exit 0"),
        ]
        return state
    }

    /// Everything on, written by OpenRouter.
    static func openRouter(folder: URL) -> SettingsState {
        var state = on(folder: folder)
        state.settings.providerSettings.pick = .openRouter
        let selection = ProviderFactory.Selection(provider: .openRouter, model: ModelCatalog.defaultModel, fellThroughFrom: nil)
        state.status = status(summary: .success(selection), dictation: .success(selection), [.openRouter: .available(detail: "API key set")])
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
        state.detectionProblem = SettingsText.callDetectionFailed("-50")
        state.apps[.claudeCode] = .otherLaunch(command: "/Applications/Old/Kleoth.app/Contents/Helpers/kleoth")
        state.apps[.cursor] = .unreadable("Its settings file isn't JSON.")
        return state
    }

    /// Everything on, with no AI that works.
    static func promptWithoutAI(folder: URL) -> SettingsState {
        var state = on(folder: folder)
        state.settings.providerSettings.pick = nil
        state.status = status(summary: .failure(.noProvider), dictation: .failure(.noProvider))
        return state
    }

    /// Claude Code writes, a local server that is not running draws.
    static func coversOnServer(folder: URL) -> SettingsState {
        var state = on(folder: folder)
        state.settings.coverSettings.engine = .localServer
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

    /// Covers by each engine, in each of its states.
    static func coverEngines(folder: URL) -> [SettingsState] {
        let ollama = ProviderAvailability.available(detail: "localhost:11434 · 1 model", models: ["qwen3:14b"])
        let states: [(String, CoverEngine, ProviderSnapshot)] = [
            ("Codex ready", .codex, [.codex: .available(detail: "Codex 0.153.4 · signed in")]),
            ("Codex not signed in", .codex, [.codex: .unavailable(reason: "Not signed in")]),
            ("Codex not installed", .codex, [:]),
            ("Codex did not answer", .codex, [.codex: .unavailable(reason: "Did not answer")]),
            ("no OpenRouter key", .openRouter, [.openRouter: .unavailable(reason: "No API key")]),
            ("no image model on the server", .localServer, [.localServer: ollama]),
            ("no server", .localServer, [.localServer: .unavailable(reason: "No server at http://localhost:11434")]),
        ]
        return states.map { name, engine, known in
            var state = on(folder: folder)
            state.name = name
            state.settings.coverSettings.engine = engine
            state.status = ProviderStatus(snapshot: state.status.snapshot.merging(known) { $1 },
                                          summary: state.status.summary, dictation: state.status.dictation)
            return state
        }
    }

    private static func switchedOn(folder: URL) -> KleothCore.Settings {
        KleothCore.Settings(
            outputDir: folder, defaultModel: ModelCatalog.defaultModel, transcriptionLanguage: "de", autoTranscribe: true,
            dictationEnabled: true, dictationPolishAlways: true, meetingDetection: true,
            coverSettings: CoverSettings(engine: .openRouter), liveCheck: LiveCheckSettings(enabled: true), personalContext: true,
            afterMeeting: AfterMeetingSettings(commandEnabled: true, remindersEnabled: true, notesEnabled: true,
                                               webhookEnabled: true, promptEnabled: true, agentEnabled: true))
    }

    static func status(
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
