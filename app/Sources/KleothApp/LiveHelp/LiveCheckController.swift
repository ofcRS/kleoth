import AppKit
import Foundation
import KeyboardShortcuts
import KleothCapture
import KleothCore
import os

extension KeyboardShortcuts.Name {
    /// "Check that" (live-check design §3.8). ⌥⌘A unless the recording
    /// shortcut already took it; the user records another in Settings. Held
    /// only while a meeting records with the feature on (`LiveCheckHotkey`),
    /// so it is never grabbed system-wide otherwise. (The library registers a
    /// default when it first seeds it, and a newly recorded one at once:
    /// `applyHotkey` lets go of both.)
    static let liveCheck = Self("liveCheck", default: LiveCheckController.defaultShortcut)
}

/// "Check that" during a meeting (live-check design, docs/plans/2026-12-03-live-check.md):
/// the hotkey, one request at a time (``LiveCheckMachine``), the meeting's
/// ``LiveCheckSession`` with its preparation and background transcription
/// (§11), the card and the Settings Test.
///
/// Recording never waits on any of it: the capture only feeds the in-memory
/// tail (`Recorder.liveTailSeconds`), and every step here runs off a press,
/// a timer, or the session's own background loop, which only reads the tail.
@MainActor
final class LiveCheckController: ObservableObject {
    private(set) static var shared: LiveCheckController?

    /// The one instance: `KleothApp` (Settings) and `AppDelegate` (start)
    /// both ask; whichever asks first creates it.
    static func sharedInstance() -> LiveCheckController {
        if let shared { return shared }
        let controller = LiveCheckController()
        shared = controller
        return controller
    }

    nonisolated static let defaultShortcut: KeyboardShortcuts.Shortcut? = {
        let candidate = KeyboardShortcuts.Shortcut(.a, modifiers: [.option, .command])
        return KeyboardShortcuts.getShortcut(for: .toggleRecording) == candidate ? nil : candidate
    }()

    private static let log = Logger(subsystem: "dev.kleoth", category: "LiveCheck")

    @Published private(set) var settings = LiveCheckSettings()
    /// What the card shows. Only this controller changes it.
    @Published private(set) var machine = LiveCheckMachine()
    /// The Settings Test's last result, nil while none.
    @Published private(set) var testResult: TestResult?
    @Published private(set) var isTesting = false
    /// The shortcut is the recording shortcut's: never registered, and
    /// Settings says so.
    @Published private(set) var shortcutCollides = false
    /// The current request has been asking for ``slowAskSeconds``: the card
    /// says the agent is still looking.
    @Published private(set) var isSlowAsk = false
    private var slowAskTask: Task<Void, Never>?
    static let slowAskSeconds: TimeInterval = 30
    /// The current request's words are in and it waits for the meeting's
    /// preparation run to end (§11): the card says so.
    @Published private(set) var isWaitingForPreparation = false

    /// A request is transcribing or waiting for the agent, or the meeting's
    /// preparation runs: the updater holds its relaunch meanwhile (a Retry or
    /// a preparation can outlive the meeting).
    var isRequestInFlight: Bool { machine.phase.isInFlight || preparation != nil }

    enum TestResult: Equatable {
        case passed(String)
        case failed(String)
    }

    private var started = false
    private var hotkeyRegistered = false
    /// The recording meeting's checks: one per meeting, whatever the
    /// settings do meanwhile (the session itself moves to a new thread when
    /// the connection settings change, and reads the rest at each press).
    private var session: LiveCheckSession?
    /// The meeting folder `session` belongs to.
    private var sessionDirectory: URL?
    /// The meeting as the last press described it: a Retry after the
    /// meeting stopped may still need it for a seed.
    private var lastMeeting: LiveCheckMeeting?
    private var request: Task<Void, Never>?
    /// The meeting's preparation: waiting for its moment, then running.
    private var preparation: Task<Void, Never>?
    private var cardTimer: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private lazy var card = LiveCheckCardController(controller: self)

    /// Notices ("No meeting is recording") leave on their own after this.
    static let noticeSeconds: UInt64 = 6

    // MARK: - Lifecycle

    /// Launch: read the settings and follow meetings: the hotkey is held
    /// while one records, and a new one never inherits the last one's thread.
    func start() {
        guard !started, !DemoMode.isOn else { return }
        started = true
        reload()
        RecordingController.shared?.addCaptureObserver { [weak self] event in
            switch event {
            case let .started(_, directory): self?.meetingStarted(directory: directory)
            case .finalizing, .stopFailed: self?.meetingStopped()
            case .saved: break
            }
            // `isRecording` has changed before every event (true at `.started`,
            // false from `.finalizing` / `.stopFailed`).
            self?.applyHotkey()
        }
    }

    /// Re-reads the settings (after any write) and registers or lets go of the hotkey.
    func reload() {
        let wasEnabled = settings.enabled
        settings = AppConfig.settings().liveCheck
        applyHotkey()
        // "Your agent" after a meeting goes over this connection (design 2026-12-08 §5).
        AfterMeetingController.shared?.refreshConnection()
        // Turned off: whatever the card shows goes, a request in flight is cancelled.
        if wasEnabled, !settings.enabled, machine.phase.isInFlight || machine.cardVisible {
            perform(machine.close())
        }
        // Switched off mid-meeting: no more chunks, at once, for the rest of
        // the meeting; no preparation that has not started. (Switched on:
        // from the next meeting, whose ring is sized for it.) A preparation
        // already running finishes and records itself; killing ssh would not
        // stop it on the VM.
        if !settings.enabled || !settings.backgroundTranscription, let session {
            Task { await session.stopBackground() }
        }
        if !settings.enabled || !settings.prepare, preparationPending {
            cancelPreparation()
        }
    }

    /// Either shortcut was recorded or cleared in Settings.
    func shortcutsChanged() {
        applyHotkey()
    }

    /// Settings' main switch. On writes the feature and both §11 switches
    /// (`LiveCheckSettings.turnedOnValues`): their captions are right under
    /// it, where the user switches either off. Off writes only the feature.
    func setEnabled(_ on: Bool) {
        guard !DemoMode.isOn else { return }
        if on {
            // The switches first: the feature's own write re-reads everything once.
            for (key, value) in LiveCheckSettings.turnedOnValues where key != LiveCheckSettings.Key.enabled {
                _ = Keychain.set(value, key)
            }
        }
        set(on ? "true" : "false", for: LiveCheckSettings.Key.enabled)
    }

    /// Off, ready, or on and missing what a press needs (Settings' hint, the
    /// Overview). The hotkey is held only when ready.
    var readiness: FeatureReadiness {
        settings.readiness(hasScribeKey: demoHasKey || !(AppConfig.credentials().elevenLabsKey ?? "").isEmpty)
    }

    /// A demo picture shows a key (a demo launch itself never has one).
    private var demoHasKey = false

    /// What Settings shows in a demo picture. Nothing is written, no hotkey is held.
    func showInDemo(settings: LiveCheckSettings, hasKey: Bool, testResult: TestResult? = nil, shortcutCollides: Bool = false) {
        guard DemoMode.isOn else { return }
        demoHasKey = hasKey
        self.settings = settings
        self.testResult = testResult
        self.shortcutCollides = shortcutCollides
    }

    /// The agent sheet's Save or Turn On: its changes, then the switch, so
    /// Check that is never on before its values. A cleared field shows
    /// config.json's value again. A write the Keychain refuses stops nothing:
    /// memory holds it, and Try Again writes it.
    func save(_ changes: [SettingsChange], turningOn: Bool) {
        guard !DemoMode.isOn else { return }
        for change in changes { _ = Keychain.set(change.value, change.key) }
        if turningOn { setEnabled(true) } else { reload() }
    }

    /// Settings' switch turned on without a host or project: both, checked,
    /// then the switch (an invalid value leaves it off and says why).
    func turnOn(host: String, project: String) -> String? {
        guard !DemoMode.isOn else { return nil }
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try LiveCheckValidation.host(host)
            _ = try LiveCheckValidation.project(project)
        } catch {
            return String(describing: error)
        }
        _ = Keychain.set(host, LiveCheckSettings.Key.host)
        _ = Keychain.set(project, LiveCheckSettings.Key.project)
        setEnabled(true)
        return nil
    }

    /// Whether a press could happen now (`LiveCheckSettings.readyForPresses`):
    /// the background sends audio and the preparation starts only then.
    private func readyForPresses() -> Bool {
        let hotkey = LiveCheckHotkey.state(
            enabled: settings.enabled && started,
            meetingRecording: RecordingController.shared?.isRecording ?? false,
            demo: DemoMode.isOn,
            shortcut: KeyboardShortcuts.getShortcut(for: .liveCheck),
            recordShortcut: KeyboardShortcuts.getShortcut(for: .toggleRecording)
        )
        let hasKey = !(AppConfig.credentials().elevenLabsKey ?? "").isEmpty
        return settings.readyForPresses(hasScribeKey: hasKey, hotkey: hotkey)
    }

    /// Holds the hotkey exactly while `LiveCheckHotkey` says so. The library
    /// registers per key combination: letting go of the Check that keys also
    /// lets go of the recording shortcut when the two were the same (a
    /// collision, or a recorded change from one to the other), so the
    /// recording shortcut is re-registered last, every time.
    private func applyHotkey() {
        let shortcut = KeyboardShortcuts.getShortcut(for: .liveCheck)
        // Held only when READY (design 2026-12-08 §2): on without a host, a
        // project or an ElevenLabs key, a press would only say "not set" mid-meeting.
        let state = LiveCheckHotkey.state(
            enabled: readiness.isReady && started,
            meetingRecording: RecordingController.shared?.isRecording ?? false,
            demo: DemoMode.isOn,
            shortcut: shortcut,
            recordShortcut: KeyboardShortcuts.getShortcut(for: .toggleRecording)
        )
        shortcutCollides = state == .collides
        if state == .on {
            if hotkeyRegistered {
                KeyboardShortcuts.enable(.liveCheck)   // a newly recorded combination
            } else {
                KeyboardShortcuts.onKeyUp(for: .liveCheck) {
                    Task { @MainActor in LiveCheckController.shared?.press() }
                }
                hotkeyRegistered = true
            }
        } else {
            if hotkeyRegistered {
                KeyboardShortcuts.removeHandler(for: .liveCheck)
                hotkeyRegistered = false
            } else if KeyboardShortcuts.isEnabled(for: .liveCheck) {
                // Registered by the library itself (a seeded default, a
                // newly recorded combination), with no handler.
                KeyboardShortcuts.disable(.liveCheck)
            }
        }
        // Idempotent; nothing else in the app ever disables it.
        KeyboardShortcuts.enable(.toggleRecording)
    }

    /// The new meeting's setup, waiting for its turn.
    private var meetingSetup: Task<Void, Never>?

    /// A new meeting supersedes whatever the last one left: its request is
    /// cancelled (the ssh process killed), its thread forgotten — at once,
    /// so no press can reach the old session. With the feature on, the new
    /// meeting's session is set up a main-actor turn later, off the
    /// recording's synchronous start (the calendar lookup and the dictionary
    /// read run off the main actor): background transcription, and the
    /// preparation ``LiveCheckPreparation/delaySeconds`` in (design §11). A
    /// press that comes first makes the same session itself (`session(for:)`).
    private func meetingStarted(directory: URL) {
        if machine.phase.isInFlight || machine.cardVisible { perform(machine.close()) }
        if let session { Task { await session.stopBackground() } }
        cancelPreparation()
        meetingSetup?.cancel()
        meetingSetup = nil
        session = nil
        sessionDirectory = nil
        lastMeeting = nil
        guard settings.enabled, !DemoMode.isOn else { return }
        meetingSetup = Task { [weak self] in
            await self?.setUpMeeting(directory: directory)
        }
    }

    private func setUpMeeting(directory: URL) async {
        guard let recording = RecordingController.shared,
              let facts = await recording.liveMeetingFactsLookingUpCalendar(),
              !Task.isCancelled, settings.enabled, facts.directory == directory,
              recording.liveMeetingFacts()?.directory == directory,
              let tail = facts.tail
        else { return }
        let session = session(for: facts)
        if settings.backgroundTranscription, let transcriber = await makeTranscriberOffMain(), !Task.isCancelled,
           sessionDirectory == directory {
            let gate: @Sendable () async -> Bool = { [weak self] in await self?.readyForPresses() ?? false }
            Task { await session.startBackground(tail: tail, transcriber: transcriber, gate: gate) }
        }
        if settings.prepare, !Task.isCancelled, sessionDirectory == directory { schedulePreparation(directory: directory) }
    }

    /// The capture slot is free: no more chunks, and a preparation that has
    /// not started never will (a meeting stopped within its delay makes no
    /// thread). One running finishes and records itself. The session stays
    /// for a Retry.
    private func meetingStopped() {
        meetingSetup?.cancel()
        meetingSetup = nil
        if let session { Task { await session.stopBackground() } }
        if preparationPending { cancelPreparation() }
    }

    // MARK: - Preparation (§11)

    /// The preparation is still waiting for its moment (not yet started on the VM).
    private var preparationPending = false

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        preparationPending = false
    }

    /// The meeting's thread, started ``LiveCheckPreparation/delaySeconds``
    /// after the recording: skipped when the meeting stopped, the feature or
    /// the setting went off, no press could happen then (the settings can't
    /// reach T3, no ElevenLabs key, no usable shortcut), or a press came first.
    private func schedulePreparation(directory: URL) {
        preparationPending = true
        preparation = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LiveCheckPreparation.delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.preparationPending = false
            guard self.settings.enabled, self.settings.prepare, self.readyForPresses(),
                  let facts = await RecordingController.shared?.liveMeetingFactsLookingUpCalendar(),
                  !Task.isCancelled, facts.directory == directory,
                  let session = self.session, self.sessionDirectory == directory,
                  let agent = try? self.makeAgent(self.settings)
            else {
                self.preparation = nil
                return
            }
            let meeting = self.meeting(facts)
            self.lastMeeting = meeting
            let press = LiveCheckSession.Press(settings: self.settings, meeting: meeting, agent: agent)
            let now = facts.tail?.now ?? Date().timeIntervalSince(facts.startedAt)
            Self.log.info("prepare: start")
            let entry = await session.prepare(press: press, now: now)
            if let entry {
                Self.log.info("prepare: \(entry.outcome, privacy: .public), t3 \(entry.agentSeconds ?? 0, privacy: .public) s")
            }
            if self.sessionDirectory == directory { self.preparation = nil }
        }
    }

    // MARK: - Settings

    /// One stored value (`LiveCheckSettings.Key`), then everything re-read.
    func set(_ value: String, for key: String) {
        // A demo launch writes nothing (demo-mode design): the toggle stays off.
        guard !DemoMode.isOn else { return }
        _ = Keychain.set(value, key)
        reload()
    }

    /// The Test button: ssh, `t3` and the project, nothing started. Reports
    /// the round trip, or the exact error.
    func test() {
        guard !DemoMode.isOn else { return }
        testTask?.cancel()
        let settings = self.settings
        if let problem = settings.configurationProblem {
            testResult = .failed(problem)
            return
        }
        let agent: T3Agent
        do {
            agent = try makeAgent(settings)
        } catch {
            testResult = .failed(String(describing: error))
            return
        }
        isTesting = true
        testResult = nil
        testTask = Task { [weak self] in
            let result: TestResult
            do {
                let seconds = try await agent.check(project: settings.project, timeout: 30)
                let key = AppConfig.credentials().elevenLabsKey ?? ""
                result = .passed(
                    String(format: "Reached t3 on %@ and found the project in %.1f s.", settings.host, seconds)
                        + (key.isEmpty ? " Add an ElevenLabs key (Settings → AI and Keys): Check that transcribes with Scribe." : "")
                )
            } catch is CancellationError {
                return
            } catch {
                result = .failed(String(describing: error))
            }
            self?.isTesting = false
            self?.testResult = result
        }
    }

    // MARK: - Presses

    /// The hotkey: focus the check in flight, or start a new one at once,
    /// whatever the card shows (an answer, a failure, a notice). Never
    /// dismisses: the card closes with its ✕ or its timer.
    func press() {
        guard readiness.isReady else { return }
        // The cheap checks only; the session is made when the press starts one.
        let problem = machine.phase.isInFlight ? nil : pressProblem()
        perform(machine.press(problem: problem))
    }

    /// The card's Retry.
    func retry() {
        guard case .failed(_, true) = machine.phase else { return }
        Task { [weak self] in
            guard let self else { return }
            // Settings that moved the meeting to another thread make the
            // question a new check (transcribed again), not a resend.
            let resend = await self.session?.canResend(on: self.settings.connection) ?? false
            self.perform(self.machine.retry(asking: resend), retrying: resend)
        }
    }

    /// The card's close button.
    func close() {
        perform(machine.close())
    }

    /// The card's Copy: the Say line, else the whole reply or the failure.
    func copy() {
        let text: String
        switch machine.phase {
        case let .answered(answer): text = answer.say ?? answer.full
        case let .failed(reason, _): text = reason
        case let .notice(message): text = message
        default: return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The press's notice, or nil when a check can start.
    private func pressProblem() -> String? {
        guard let facts = RecordingController.shared?.liveMeetingFacts() else {
            return "No meeting is recording. Check that works while Kleoth records a meeting."
        }
        if let problem = settings.configurationProblem { return problem }
        if facts.tail == nil {
            return "This meeting started before Check that was turned on. It works from the next meeting."
        }
        if (AppConfig.credentials().elevenLabsKey ?? "").isEmpty {
            return "Check that needs an ElevenLabs API key (Settings → AI and Keys): it transcribes the call with ElevenLabs Scribe."
        }
        return nil
    }

    private func perform(_ effects: [LiveCheckMachine.Effect], retrying: Bool = false) {
        for effect in effects {
            switch effect {
            case .start: begin(retrying: retrying)
            case .show: showCard()
            case .hide:
                cardTimer?.cancel()
                card.hide()
            case .cancel:
                request?.cancel()
                request = nil
            }
        }
    }

    private func showCard() {
        card.show()
        // The phase may have just changed under a card already up (a press over
        // an answer turns it to "Transcribing…" in place): re-measured once the
        // new phase has reached the view.
        card.refresh()
        scheduleExpiry()
    }

    /// Hides an answer after the user's timeout and a notice after a few
    /// seconds; a failure and a request in flight stay until closed.
    private func scheduleExpiry() {
        cardTimer?.cancel()
        let shown = machine.phase
        let seconds: UInt64
        switch shown {
        case .notice: seconds = Self.noticeSeconds
        case .answered where settings.cardSeconds > 0: seconds = UInt64(settings.cardSeconds)
        default: return
        }
        cardTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.perform(self.machine.expire(shown))
        }
    }

    private func begin(retrying: Bool) {
        request?.cancel()
        // The machine took a new id for this start: everything this request
        // reports carries it, and lands only while it is still the current one.
        let id = machine.requestId
        let session: LiveCheckSession
        let press: LiveCheckSession.Press
        let source: LiveCheckSession.Source?
        do {
            (session, press, source) = try prepare(needsSource: !retrying)
        } catch {
            finish(failure: String(describing: error), canRetry: false, request: id)
            return
        }
        Self.log.info("check: \(retrying ? "retry" : "press", privacy: .public)")
        watchSlowAsk()   // a Retry that resends starts in "asking"
        isWaitingForPreparation = false
        request = Task { [weak self] in
            let stage: @Sendable (LiveCheckSession.Stage) async -> Void = { stage in
                switch stage {
                case .transcribing: break
                case .waitingForPreparation: await MainActor.run { self?.markWaitingForPreparation(request: id) }
                case .asking: await MainActor.run { self?.markAsking(request: id) }
                }
            }
            do {
                let outcome: LiveCheckSession.Outcome
                if let source {
                    outcome = try await session.check(source, press: press, stage: stage)
                } else {
                    outcome = try await session.retry(press: press, stage: stage)
                }
                Self.log.info("check \(outcome.entry.number): answered, scribe \(outcome.entry.transcriptionSeconds ?? 0, privacy: .public) s, t3 \(outcome.entry.agentSeconds ?? 0, privacy: .public) s")
                self?.finish(answer: outcome.answer, request: id)
            } catch is CancellationError {
                Self.log.info("check: cancelled")
            } catch let failure as LiveCheckSession.Failure {
                Self.log.error("check failed: \(failure.entry?.outcome ?? "?", privacy: .public)")
                self?.finish(failure: failure.reason, canRetry: failure.canRetry, request: id)
            } catch {
                self?.finish(failure: String(describing: error), canRetry: true, request: id)
            }
        }
    }

    private func markAsking(request id: Int) {
        isWaitingForPreparation = false
        guard machine.asking(request: id) else { return }
        card.refresh()
        watchSlowAsk()
    }

    private func markWaitingForPreparation(request id: Int) {
        guard machine.requestId == id, case .transcribing = machine.phase else { return }
        isWaitingForPreparation = true
        card.refresh()
    }

    /// The asking card's "Still looking" line, from ``slowAskSeconds`` into
    /// the wait: the agent is asked to take up to 90 s (it reads threads and
    /// runs queries), so a long wait is expected, not a fault. A flag the
    /// card reads (not a timer in the view), so the panel is re-measured
    /// when the line appears.
    private func watchSlowAsk() {
        slowAskTask?.cancel()
        isSlowAsk = false
        guard case let .asking(since) = machine.phase else { return }
        let id = machine.requestId
        let wait = max(0, Self.slowAskSeconds - Date().timeIntervalSince(since))
        slowAskTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self, self.machine.requestId == id, case .asking = self.machine.phase else { return }
            self.isSlowAsk = true
            self.card.refresh()
        }
    }

    /// A late result of a closed or superseded request changes nothing: not
    /// the card, and not `request`, which is the current one's handle.
    private func finish(answer: LiveCheckAnswer, request id: Int) {
        guard machine.answered(answer, request: id) else { return }
        isWaitingForPreparation = false
        request = nil
        card.refresh()
        scheduleExpiry()
    }

    private func finish(failure reason: String, canRetry: Bool, request id: Int) {
        guard machine.failed(reason, canRetry: canRetry, request: id) else { return }
        isWaitingForPreparation = false
        request = nil
        card.refresh()
        cardTimer?.cancel()
    }

    /// The meeting's session (made when it started with the feature on, or
    /// on its first press; kept for the whole meeting), this press's
    /// settings, meeting facts (the context file read now) and agent, and,
    /// for a new check, the tail with the transcriber.
    private func prepare(needsSource: Bool) throws -> (LiveCheckSession, LiveCheckSession.Press, LiveCheckSession.Source?) {
        guard let facts = RecordingController.shared?.liveMeetingFacts() else {
            // A retry after the meeting stopped: the same session, the last press's meeting.
            if !needsSource, let session, let lastMeeting {
                return (session, LiveCheckSession.Press(settings: settings, meeting: lastMeeting, agent: try makeAgent(settings)), nil)
            }
            throw LiveCheckError("No meeting is recording.")
        }
        let session = session(for: facts)
        let meeting = meeting(facts)
        lastMeeting = meeting
        let press = LiveCheckSession.Press(settings: settings, meeting: meeting, agent: try makeAgent(settings))
        guard needsSource else { return (session, press, nil) }
        guard let tail = facts.tail else {
            throw LiveCheckError("This meeting started before Check that was turned on.")
        }
        guard let transcriber = makeTranscriber() else {
            throw LiveCheckError("Check that needs an ElevenLabs API key (Settings → AI and Keys).")
        }
        return (session, press, .tail(tail, transcriber))
    }

    /// The recording meeting's session, made the first time it is asked for.
    private func session(for facts: RecordingController.LiveMeetingFacts) -> LiveCheckSession {
        if let session, sessionDirectory == facts.directory { return session }
        let made = LiveCheckSession(threadName: meetingName(facts), startedAt: facts.startedAt, meetingDir: facts.directory)
        session = made
        sessionDirectory = facts.directory
        return made
    }

    /// Scribe with the user's key and dictionary; nil without a key.
    private func makeTranscriber() -> LiveTailTranscriber? {
        guard let key = AppConfig.credentials().elevenLabsKey, !key.isEmpty else { return nil }
        return LiveTailTranscriber(
            scribe: ScribeClient(apiKey: key, transport: URLSessionTransport()),
            keyterms: AppConfig.dictionaryStore.sentTerms(),
            attribution: .mixed
        )
    }

    /// ``makeTranscriber()`` with the dictionary read off the main actor
    /// (the meeting's setup).
    private func makeTranscriberOffMain() async -> LiveTailTranscriber? {
        guard let key = AppConfig.credentials().elevenLabsKey, !key.isEmpty else { return nil }
        let store = AppConfig.dictionaryStore
        let terms = await Task.detached(priority: .utility) { store.sentTerms() }.value
        return LiveTailTranscriber(
            scribe: ScribeClient(apiKey: key, transport: URLSessionTransport()), keyterms: terms, attribution: .mixed
        )
    }

    private func makeAgent(_ settings: LiveCheckSettings) throws -> T3Agent {
        let remote = try SSHT3Remote(
            settings: settings,
            controlDirectory: LiveCheckRemote.controlDirectory(),
            runner: FoundationProcessRunner()
        )
        return T3Agent(remote: remote, host: settings.host)
    }

    // MARK: - What the first press says about the meeting

    /// The meeting's name: the calendar event, else a window title that named
    /// a meeting, else the call app.
    private func meetingName(_ facts: RecordingController.LiveMeetingFacts) -> String {
        if let title = facts.calendar?.title { return title }
        if let title = facts.context.windowTitle, !title.isEmpty { return title }
        if let service = facts.context.service ?? facts.context.appName { return "\(service) call" }
        return "Meeting"
    }

    private func meeting(_ facts: RecordingController.LiveMeetingFacts) -> LiveCheckMeeting {
        let file = LiveCheckSession.contextFile(settings.contextFile)
        return LiveCheckMeeting(
            title: meetingName(facts),
            startedAt: facts.startedAt,
            app: facts.context.service ?? facts.context.appName,
            attendees: facts.calendar?.participants ?? [],
            notes: facts.calendar?.notes,
            contextFileText: file?.text,
            contextFileName: file?.name
        )
    }
}

struct LiveCheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
