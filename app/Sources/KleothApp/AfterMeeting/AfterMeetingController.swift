import AppKit
import Foundation
import KleothCore
import os

/// Runs the after-meeting actions (design `docs/plans/2026-12-06-after-meeting.md`):
/// a note in a notes folder, action items to Reminders, a webhook, a command.
/// `@MainActor`, one app-lifetime instance (the `CoverController` shape), so
/// `RecordingController`'s summary saves reach it without a view.
///
/// Never part of the pipeline: it never marks a meeting as processing and
/// never waits for, or delays, a transcription. One meeting at a time, one
/// action at a time, on its own worker; every file read, program and request
/// runs off the main actor (`AfterMeetingEngine` is nonisolated). The record
/// is the meeting's `actions.json`; what this holds in memory (the records it
/// has read, what runs, when each retry is due) is rebuilt from disk at launch.
///
/// Inert on a demo launch: `start()` refuses, nothing is queued, Settings
/// writes nothing and Reminders access is never asked for.
@MainActor
final class AfterMeetingController: ObservableObject {
    private(set) static var shared: AfterMeetingController?

    /// The one instance: `KleothApp` (views) and `AppDelegate` (start) both
    /// ask; whichever asks first creates it.
    static func sharedInstance() -> AfterMeetingController {
        if let shared { return shared }
        let controller = AfterMeetingController()
        shared = controller
        return controller
    }

    struct Running: Equatable {
        var path: String
        var action: AfterMeetingAction
    }

    enum TestResult: Equatable {
        case done(String)
        case retry(String)
        case failed(String)
    }

    @Published private(set) var settings = AfterMeetingSettings()
    /// Check that's settings: "Your agent" goes over its ssh connection
    /// (design 2026-12-08 §5). Re-read by ``refreshConnection()`` whenever
    /// Check that's settings change.
    @Published private(set) var liveCheck = LiveCheckSettings()
    /// Standardized meeting path → its record, for every meeting that has one.
    @Published private(set) var records: [String: AfterMeetingRecord] = [:]
    /// The action running now, if any.
    @Published private(set) var running: Running?
    /// Each action's latest entry across all meetings, for Settings.
    @Published private(set) var lastResults: [AfterMeetingAction: AfterMeetingScan.LastResult] = [:]
    @Published private(set) var isTesting = false
    @Published private(set) var testResult: TestResult?
    @Published private(set) var remindersAccess: ReminderStore.Access = .notAsked
    struct ReminderList: Identifiable, Equatable {
        var id: String
        var title: String
    }

    @Published private(set) var reminderLists: [ReminderList] = []
    /// Standardized meeting path → its prompt answer (`prompt-answer.md`
    /// without front matter), for the meeting page: read off the main actor
    /// when the page asks and after each run of the prompt.
    @Published private(set) var promptAnswers: [String: String] = [:]
    /// A line under the Reminders switch when access was refused.
    @Published private(set) var remindersNotice: String?

    /// For Sparkle: a relaunch waits while an action runs.
    var isBusy: Bool { running != nil }

    /// The meeting's FAILED actions that are ready and not dismissed: History's
    /// mark (one for an action turned off since could never be cleared, and
    /// an old "not set" failure is none: design 2026-12-08 §2).
    func failedActions(at directory: URL) -> [AfterMeetingAction] {
        records[Self.key(directory)]?.failedActions(among: setup.readyActions) ?? []
    }

    /// The settings with what readiness depends on outside them (Reminders
    /// access, read live: a refusal in System Settings counts at once).
    var setup: AfterMeetingSetup {
        let access = DemoMode.isOn ? remindersAccess : ReminderStore.access
        return AfterMeetingSetup(settings: settings, remindersAccess: access == .granted, liveCheck: liveCheck)
    }

    /// Check that's settings changed (`LiveCheckController.reload`): "Your
    /// agent" may be ready now, or no longer.
    func refreshConnection() {
        liveCheck = AppConfig.settings().liveCheck
    }

    /// Off, ready, or on and missing something (Settings' hint, the Overview).
    func readiness(_ action: AfterMeetingAction) -> FeatureReadiness {
        setup.readiness(action)
    }

    func record(for directory: URL) -> AfterMeetingRecord? {
        records[Self.key(directory)]
    }

    func isRunning(_ action: AfterMeetingAction, at directory: URL) -> Bool {
        running == Running(path: Self.key(directory), action: action)
    }

    /// Whether the meeting has a job queued (or running) right now.
    func isQueued(_ directory: URL) -> Bool {
        queue.contains(Self.key(directory)) || running?.path == Self.key(directory)
    }

    private var started = false
    /// Set by ``shutdown()``: the worker writes and starts nothing more.
    private var isShuttingDown = false
    /// Meeting paths waiting for the worker, in order.
    private var queue: [String] = []
    /// Meeting path → when its earliest waiting retry is due.
    private var waits: [String: Date] = [:]
    private var worker: Task<Void, Never>?
    private var timer: Timer?
    private var testTask: Task<Void, Never>?
    /// The running Test's sample folder, deleted by ``shutdown()`` if the app
    /// quits mid-Test.
    private var testParent: URL?
    private let log = Logger(subsystem: "dev.kleoth", category: "AfterMeeting")

    private init() {
        let stored = AppConfig.settings()
        settings = stored.afterMeeting
        liveCheck = stored.liveCheck
        remindersAccess = ReminderStore.access
    }

    // MARK: - Launch

    /// Launch (`AppDelegate`, never a demo launch): read every meeting's
    /// `actions.json` off the main actor, mark failures, and schedule what
    /// waits: overdue retries run now, the rest at their time.
    func start() {
        guard !started, !DemoMode.isOn else { return }
        started = true
        reload()
        // A Test's sample folder left by a quit or a crash.
        Task.detached(priority: .utility) { AfterMeetingSample.removeLeftovers() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AfterMeetingController.shared?.checkWaits() }
        }
    }

    /// Re-reads the settings and every record (after a settings write, and at launch).
    func reload() {
        let stored = AppConfig.settings()
        settings = stored.afterMeeting
        liveCheck = stored.liveCheck
        remindersAccess = ReminderStore.access
        guard started else { return }
        let root = AppConfig.settings().outputDir
        Task {
            let items = await Task.detached(priority: .utility) { AfterMeetingScan.scan(root: root) }.value
            self.apply(scan: items)
        }
        if settings.remindersEnabled { refreshReminderLists() }
    }

    private func apply(scan items: [AfterMeetingScan.Item]) {
        var records: [String: AfterMeetingRecord] = [:]
        for item in items { records[Self.key(item.directory)] = item.record }
        self.records = records
        lastResults = AfterMeetingScan.lastResults(items)
        let now = Date()
        for item in items {
            let due = AfterMeetingPlan.due(record: item.record, enabled: setup.readyActions, now: now)
            guard let first = due.first else { continue }
            schedule(Self.key(item.directory), at: first.at)
        }
        let failed = items.filter { !$0.record.failedActions.isEmpty }.count
        log.notice("scanned \(items.count, privacy: .public) records, \(failed, privacy: .public) with a failure, \(self.waits.count + self.queue.count, privacy: .public) to run")
    }

    // MARK: - Triggers

    /// The automatic hook, called by `RecordingController` right after the
    /// app saves a summary (the pipeline, Fully transcribe, an on-device
    /// rerun, Summarize; not `kleoth summarize` or a summary written outside
    /// the app). Starts each action that is on and never ran in this meeting:
    /// a re-summarize starts nothing again, but an OLD meeting re-summarized
    /// runs, for the first time, every action turned on since.
    func summaryWritten(in directory: URL) {
        guard started, !DemoMode.isOn else { return }
        // Only what is READY starts: an action on without its value records nothing.
        let enabled = setup.readyActions
        guard !enabled.isEmpty else { return }
        let engine = makeEngine()
        Task {
            let started = await Task.detached(priority: .utility) { () -> Bool in
                let record = engine.store.load(in: directory)
                var any = false
                for action in AfterMeetingPlan.automatic(enabled: enabled, record: record) {
                    if (try? engine.begin(action, in: directory, trigger: .automatic)) != nil { any = true }
                }
                // Or one that waited for this summary.
                return any || !AfterMeetingPlan.due(record: record, enabled: enabled, now: Date()).isEmpty
            }.value
            guard started else { return }
            self.refreshRecord(at: directory)
            self.enqueue(Self.key(directory))
        }
    }

    /// Run / Run again on the meeting page: a new round of `action`, by hand,
    /// keeping what it made before (reminders, the note's file).
    func runAgain(_ action: AfterMeetingAction, in directory: URL) {
        // Not on settings that can't be read: every action reads as off then,
        // and a round begun now would wait in `actions.json` as pending.
        guard started, !DemoMode.isOn, Keychain.isAvailable, !isRunning(action, at: directory) else { return }
        let engine = makeEngine()
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                (try? engine.begin(action, in: directory, trigger: .byHand)) != nil
            }.value
            guard ok else { return }
            self.refreshRecord(at: directory)
            self.enqueue(Self.key(directory))
        }
    }

    /// Add to Reminders on the meeting page, whether or not the automation is
    /// on. Asks for access if macOS never did; no setting is written.
    func addToReminders(_ items: [ActionItem], in directory: URL) async -> ReminderAddResult {
        guard !DemoMode.isOn else { return .failed("Off in a demo.") }
        // The list picked in Settings would not be known.
        guard Keychain.isAvailable else { return .failed(RecordingController.settingsUnreadableMessage) }
        if ReminderStore.access == .notAsked { await requestRemindersAccess() }
        guard ReminderStore.access == .granted else { return .noAccess }
        let settings = settings, userName = RecordingController.shared?.userName ?? ""
        let result = await Task.detached(priority: .userInitiated) { () -> ReminderAddResult in
            do {
                return await AfterMeetingReminders.add(
                    items, of: try AfterMeetingMeeting.load(from: directory), settings: settings, userName: userName,
                    backend: ReminderStore.shared)
            } catch {
                return .failed((error as? AfterMeetingMeeting.LoadError)?.description ?? error.localizedDescription)
            }
        }.value
        refreshRecord(at: directory)
        return result
    }

    /// What a summary written now would start by itself in this meeting, for
    /// the page to say before the click (`summaryWritten` here and in
    /// `CoverController` decide the same).
    func afterSummary(in directory: URL) -> [AfterSummaryStep] {
        let covers = RecordingController.shared?.settings.coverSettings ?? CoverSettings()
        let draws = covers.engine != nil && covers.automatic && CoverStore().acceptsAutomaticCover(in: directory)
        return AfterMeetingPlan.afterSummary(
            enabled: setup.readyActions, record: record(for: directory) ?? AfterMeetingRecord(), cover: draws ? covers.engine : nil)
    }

    /// Dismiss on the meeting page: the failure stays in `actions.json` but
    /// leaves History's mark; nothing starts again by itself.
    func dismiss(_ action: AfterMeetingAction, in directory: URL) {
        guard started, !DemoMode.isOn else { return }
        let engine = makeEngine()
        Task {
            _ = await Task.detached(priority: .userInitiated) { try? engine.dismiss(action, in: directory) }.value
            self.refreshRecord(at: directory)
        }
    }

    /// The app quits (`applicationWillTerminate`, synchronously): the command
    /// running now is stopped with its whole process group (TERM, then KILL
    /// after half a second), its round stays pending in `actions.json` (the
    /// attempt was counted before it ran) and resumes at the next launch, and
    /// a Test's sample folder is deleted.
    func shutdown() {
        isShuttingDown = true
        timer?.invalidate()
        timer = nil
        AfterMeetingCommand.running.stopAll(grace: 0.5)
        if let testParent { try? FileManager.default.removeItem(at: testParent) }
        testParent = nil
    }

    // MARK: - The worker

    private func enqueue(_ path: String) {
        guard !isShuttingDown else { return }
        waits[path] = nil
        if !queue.contains(path), running?.path != path { queue.append(path) }
        updateTimer()
        guard worker == nil else { return }
        worker = Task { await self.drain() }
    }

    /// Runs every due action of every queued meeting, one at a time.
    private func drain() async {
        while !queue.isEmpty {
            let path = queue.removeFirst()
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            // The record is re-read before each action, so one switched off (or
            // a meeting deleted) meanwhile is skipped. Each action runs at most
            // once per pass: a record that could not be written must not spin.
            var ran: Set<AfterMeetingAction> = []
            while true {
                let enabled = setup.readyActions
                let record = await Task.detached(priority: .utility) { AfterMeetingStore().load(in: directory) }.value
                let due = AfterMeetingPlan.due(record: record, enabled: enabled, now: Date())
                guard let next = due.first else { break }
                if ran.contains(next.action) {
                    schedule(path, at: Date().addingTimeInterval(AfterMeetingRetry.delays[0]))
                    break
                }
                if next.at > Date() {
                    schedule(path, at: next.at)
                    break
                }
                ran.insert(next.action)
                running = Running(path: path, action: next.action)
                let engine = makeEngine()
                let attempt = await engine.run(next.action, in: directory)
                running = nil
                guard !isShuttingDown else { return }
                switch attempt {
                case .ran(let entry, _):
                    log.notice("\(next.action.rawValue, privacy: .public) in \(directory.lastPathComponent, privacy: .public): \(entry.state.rawValue, privacy: .public), attempt \(entry.attempts, privacy: .public)")
                    if let error = entry.lastError { log.notice("… \(error, privacy: .private)") }
                case .runningElsewhere:
                    // `kleoth actions run` (or another copy) holds the meeting: look again in a minute.
                    log.notice("\(directory.lastPathComponent, privacy: .public): busy elsewhere, again in 60 s")
                    schedule(path, at: Date().addingTimeInterval(AfterMeetingRetry.delays[0]))
                case .waitsForSummary:
                    // `summaryWritten` comes back to it; a summary written elsewhere is found here.
                    log.notice("\(directory.lastPathComponent, privacy: .public): waits for a new summary")
                    schedule(path, at: Date().addingTimeInterval(AfterMeetingRetry.delays[2]))
                case .nothingPending:
                    break    // nothing pending after all, or the folder is gone
                }
                guard case .ran = attempt else { break }
                refreshRecord(at: directory)
            }
            refreshRecord(at: directory)
        }
        worker = nil
        updateTimer()
    }

    private func schedule(_ path: String, at date: Date) {
        if date <= Date() {
            enqueue(path)
            return
        }
        if let known = waits[path], known <= date { return }
        waits[path] = date
        updateTimer()
    }

    /// Every 30 s while a retry waits (wall-clock: a Mac that slept past one
    /// runs it on wake); nothing ticks when nothing waits.
    private func updateTimer() {
        if waits.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
                MainActor.assumeIsolated { AfterMeetingController.shared?.checkWaits() }
            }
            timer?.tolerance = 5
        }
    }

    private func checkWaits() {
        let now = Date()
        for (path, date) in waits where date <= now { enqueue(path) }
    }

    /// Reads the meeting's prompt answer, if it has one (the meeting page).
    func loadPromptAnswer(at directory: URL) {
        let key = Self.key(directory)
        Task {
            let answer = await Task.detached(priority: .utility) { () -> String? in
                let url = directory.appendingPathComponent(AfterMeetingPrompt.answerFileName)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                let body = AfterMeetingPrompt.answerBody(of: text)
                return body.isEmpty ? nil : body
            }.value
            self.promptAnswers[key] = answer
        }
    }

    func promptAnswer(at directory: URL) -> String? {
        promptAnswers[Self.key(directory)]
    }

    private func refreshRecord(at directory: URL) {
        let key = Self.key(directory)
        Task {
            let record = await Task.detached(priority: .utility) { AfterMeetingStore().load(in: directory) }.value
            if record[.prompt] != nil { self.loadPromptAnswer(at: directory) }
            if record.isEmpty { self.records[key] = nil } else { self.records[key] = record }
            var latest = self.lastResults
            // An old "not set" failure is no result (as in `AfterMeetingScan.lastResults`; review §14 item 4).
            for (action, entry) in record.entries where !entry.isSetupFailure {
                if let known = latest[action], known.entry.lastActivity > entry.lastActivity { continue }
                latest[action] = AfterMeetingScan.LastResult(directory: directory, entry: entry)
            }
            self.lastResults = latest
        }
    }

    private func makeEngine() -> AfterMeetingEngine {
        AfterMeetingEngine(
            settings: settings,
            userName: RecordingController.shared?.userName ?? "",
            reminders: ReminderStore.shared,
            promptBackend: { try await AppConfig.makePromptBackend() },
            agentLink: .ssh(connection: liveCheck, runner: AfterMeetingCommand.runner)
        )
    }

    // MARK: - Settings

    /// Writes one setting into the Keychain item and re-reads everything. A
    /// cleared field is stored as `AfterMeetingSettings.clearedValue` (the item
    /// drops an empty string, and config.json's value would show again). A
    /// demo launch writes nothing.
    func set(_ value: String, for key: String) {
        guard !DemoMode.isOn else { return }
        store(value, for: key)
        reload()
    }

    private func store(_ value: String, for key: String) {
        let cleared = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        _ = Keychain.set(cleared ? AfterMeetingSettings.clearedValue : value, key)
    }

    /// A sheet's Save or Turn On: its changes, then `action`'s switch, so the
    /// switch is never on before its values. The agent's connection is Check
    /// that's (`live_check_*`), where a cleared field shows config.json's value
    /// again. A write the Keychain refuses stops nothing: memory holds it, and
    /// Try Again writes it.
    func save(_ changes: [SettingsChange], turningOn action: AfterMeetingAction?) {
        guard !DemoMode.isOn else { return }
        var changedConnection = false
        for change in changes {
            if LiveCheckSettings.Key.all.contains(change.key) {
                _ = Keychain.set(change.value, change.key)
                changedConnection = true
            } else {
                store(change.value, for: change.key)
            }
        }
        if let action { store("true", for: AfterMeetingSettings.Key.enabled(action)) }
        if changedConnection { LiveCheckController.shared?.reload() }
        reload()    // the connection too
    }

    /// Turns `action` on with the value it needs (Settings asked for it: a
    /// folder, a program, a URL), the value first so the switch never reads
    /// on without it.
    func turnOn(_ action: AfterMeetingAction, value: String? = nil, for key: String? = nil) {
        guard !DemoMode.isOn else { return }
        if let value, let key { _ = Keychain.set(value, key) }
        set("true", for: AfterMeetingSettings.Key.enabled(action))
    }

    /// The Reminders switch: on asks for access first (the system prompt the
    /// first time) and stays off when it is refused.
    func setRemindersEnabled(_ on: Bool) {
        guard !DemoMode.isOn else { return }
        guard on else {
            remindersNotice = nil
            set("false", for: AfterMeetingSettings.Key.reminders)
            return
        }
        Task {
            let granted = await ReminderStore.shared.requestAccess()
            self.remindersAccess = ReminderStore.access
            if granted {
                self.remindersNotice = nil
                self.set("true", for: AfterMeetingSettings.Key.reminders)
            } else {
                self.remindersNotice = "Kleoth has no access to Reminders. Allow it in System Settings → Privacy & Security → Reminders, then turn this on again."
            }
        }
    }

    /// Permissions' button: asks macOS and nothing else, so the switch stays as it is.
    func requestRemindersAccess() async {
        guard !DemoMode.isOn else { return }
        _ = await ReminderStore.shared.requestAccess()
        remindersAccess = ReminderStore.access
        guard remindersAccess == .granted else { return }
        remindersNotice = nil
        refreshReminderLists()
    }

    func refreshReminderLists() {
        guard !DemoMode.isOn else { return }    // `showInDemo` sets them
        guard ReminderStore.access == .granted else {
            reminderLists = []
            return
        }
        Task {
            let lists = await ReminderStore.shared.lists()
            self.reminderLists = lists.map { ReminderList(id: $0.id, title: $0.title) }
        }
    }

    /// Settings' Test: the command once on the invented sample meeting.
    func testCommand() {
        guard !DemoMode.isOn, !isTesting else { return }
        isTesting = true
        testResult = nil
        let settings = self.settings
        let parent = AfterMeetingSample.newParent()
        testParent = parent
        testTask = Task {
            let outcome = await AfterMeetingSample.testCommand(settings: settings, parent: parent)
            self.isTesting = false
            if self.testParent == parent { self.testParent = nil }
            switch outcome {
            case .done(let detail): self.testResult = .done(detail ?? "Exit 0")
            case .transient(let line, _): self.testResult = .retry(line)
            case .permanent(let line): self.testResult = .failed(line)
            }
        }
    }

    /// A new random webhook secret (32 bytes, hex); nil when macOS gives no random bytes.
    static func newWebhookSecret() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// What Settings and a meeting's page show in a demo picture. Nothing is written.
    func showInDemo(
        settings: AfterMeetingSettings, liveCheck: LiveCheckSettings, remindersAccess: ReminderStore.Access,
        reminderLists: [ReminderList] = [], lastResults: [AfterMeetingAction: AfterMeetingScan.LastResult] = [:],
        testResult: TestResult? = nil, records: [URL: AfterMeetingRecord] = [:]
    ) {
        guard DemoMode.isOn else { return }
        self.settings = settings
        self.liveCheck = liveCheck
        self.remindersAccess = remindersAccess
        self.reminderLists = reminderLists
        self.lastResults = lastResults
        self.testResult = testResult
        self.records = Dictionary(uniqueKeysWithValues: records.map { (Self.key($0.key), $0.value) })
    }

    // MARK: - Helpers

    static func key(_ directory: URL) -> String {
        directory.standardizedFileURL.path
    }
}
