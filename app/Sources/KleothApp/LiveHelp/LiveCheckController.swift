import AppKit
import Foundation
import KeyboardShortcuts
import KleothCapture
import KleothCore
import os

extension KeyboardShortcuts.Name {
    /// "Check that" (live-check design §3.8). ⌥⌘A unless the recording
    /// shortcut already took it; the user records another in Settings. The
    /// handler is registered only while the feature is on, so the shortcut is
    /// never grabbed system-wide while it is off.
    static let liveCheck = Self("liveCheck", default: LiveCheckController.defaultShortcut)
}

/// "Check that" during a meeting (live-check design, docs/plans/2026-12-03-live-check.md):
/// the hotkey, one request at a time (``LiveCheckMachine``), the meeting's
/// ``LiveCheckSession``, the card and the Settings Test.
///
/// Recording never waits on any of it: the capture only feeds the in-memory
/// tail (`Recorder.liveTailSeconds`), and every step here runs off a press.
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

    enum TestResult: Equatable {
        case passed(String)
        case failed(String)
    }

    private var started = false
    private var hotkeyRegistered = false
    private var session: LiveCheckSession?
    /// The meeting folder and settings `session` was made for.
    private var sessionKey: (directory: URL, settings: LiveCheckSettings)?
    private var request: Task<Void, Never>?
    private var cardTimer: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private lazy var card = LiveCheckCardController(controller: self)

    /// Notices ("No meeting is recording") leave on their own after this.
    static let noticeSeconds: UInt64 = 6

    // MARK: - Lifecycle

    /// Launch: read the settings, register the hotkey when on, and follow
    /// meetings so a new one never inherits the last one's thread.
    func start() {
        guard !started, !DemoMode.isOn else { return }
        started = true
        reload()
        RecordingController.shared?.addCaptureObserver { [weak self] event in
            if case .started = event { self?.meetingStarted() }
        }
    }

    /// Re-reads the settings (after any write) and registers or removes the hotkey.
    func reload() {
        settings = AppConfig.settings().liveCheck
        applyHotkey()
    }

    private func applyHotkey() {
        let wanted = settings.enabled && started && !DemoMode.isOn
        if wanted, !hotkeyRegistered {
            KeyboardShortcuts.onKeyUp(for: .liveCheck) {
                Task { @MainActor in LiveCheckController.shared?.press() }
            }
            hotkeyRegistered = true
        } else if !wanted, hotkeyRegistered {
            KeyboardShortcuts.removeHandler(for: .liveCheck)
            hotkeyRegistered = false
            perform(machine.close())
        }
    }

    /// A new meeting supersedes whatever the last one left: its request is
    /// cancelled (the ssh process killed), its thread forgotten.
    private func meetingStarted() {
        if machine.phase.isInFlight || machine.cardVisible { perform(machine.close()) }
        session = nil
        sessionKey = nil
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
                        + (key.isEmpty ? " Add an ElevenLabs key (Settings → Accounts): Check that transcribes with Scribe." : "")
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

    /// The hotkey: start a check, focus the one in flight, or dismiss the card.
    func press() {
        guard settings.enabled else { return }
        // The cheap checks only; the session is made when the press starts one.
        let problem = machine.phase.isInFlight || machine.cardVisible ? nil : pressProblem()
        perform(machine.press(problem: problem))
    }

    /// The card's Retry.
    func retry() {
        guard case .failed(_, true) = machine.phase else { return }
        Task { [weak self] in
            guard let self else { return }
            let resend = await self.session?.hasPendingQuestion ?? false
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
            return "Check that needs an ElevenLabs API key (Settings → Accounts): it transcribes the call with ElevenLabs Scribe."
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
        let session: LiveCheckSession
        let source: LiveCheckSession.Source?
        do {
            (session, source) = try prepare(needsSource: !retrying)
        } catch {
            finish(failure: String(describing: error), canRetry: false)
            return
        }
        Self.log.info("check: \(retrying ? "retry" : "press", privacy: .public)")
        request = Task { [weak self] in
            let stage: @Sendable (LiveCheckSession.Stage) async -> Void = { stage in
                guard stage == .asking else { return }
                await MainActor.run { self?.markAsking() }
            }
            do {
                let outcome: LiveCheckSession.Outcome
                if let source {
                    outcome = try await session.check(source, stage: stage)
                } else {
                    outcome = try await session.retry(stage: stage)
                }
                Self.log.info("check \(outcome.entry.number): answered, scribe \(outcome.entry.transcriptionSeconds ?? 0, privacy: .public) s, t3 \(outcome.entry.agentSeconds ?? 0, privacy: .public) s")
                self?.finish(answer: outcome.answer)
            } catch is CancellationError {
                Self.log.info("check: cancelled")
            } catch let failure as LiveCheckSession.Failure {
                Self.log.error("check failed: \(failure.entry?.outcome ?? "?", privacy: .public)")
                self?.finish(failure: failure.reason, canRetry: failure.canRetry)
            } catch {
                self?.finish(failure: String(describing: error), canRetry: true)
            }
        }
    }

    private func markAsking() {
        guard case .transcribing = machine.phase else { return }
        machine.asking()
        card.refresh()
    }

    private func finish(answer: LiveCheckAnswer) {
        request = nil
        machine.answered(answer)
        card.refresh()
        scheduleExpiry()
    }

    private func finish(failure reason: String, canRetry: Bool) {
        request = nil
        machine.failed(reason, canRetry: canRetry)
        card.refresh()
        cardTimer?.cancel()
    }

    /// The meeting's session (made on its first press, kept while the meeting
    /// and the settings stay the same) and, for a new check, the tail with
    /// the transcriber.
    private func prepare(needsSource: Bool) throws -> (LiveCheckSession, LiveCheckSession.Source?) {
        guard let facts = RecordingController.shared?.liveMeetingFacts() else {
            if !needsSource, let session { return (session, nil) }   // a retry after the meeting stopped
            throw LiveCheckError("No meeting is recording.")
        }
        if session == nil || sessionKey?.directory != facts.directory || sessionKey?.settings != settings {
            session = LiveCheckSession(
                configuration: .init(settings: settings, meeting: meeting(facts), threadTitle: threadTitle(facts)),
                agent: try makeAgent(settings),
                meetingDir: facts.directory
            )
            sessionKey = (facts.directory, settings)
        }
        guard let session else { throw LiveCheckError("No session.") }
        guard needsSource else { return (session, nil) }
        guard let tail = facts.tail else {
            throw LiveCheckError("This meeting started before Check that was turned on.")
        }
        guard let key = AppConfig.credentials().elevenLabsKey, !key.isEmpty else {
            throw LiveCheckError("Check that needs an ElevenLabs API key (Settings → Accounts).")
        }
        let transcriber = LiveTailTranscriber(
            scribe: ScribeClient(apiKey: key, transport: URLSessionTransport()),
            keyterms: AppConfig.dictionaryStore.sentTerms(),
            attribution: .mixed
        )
        return (session, .tail(tail, transcriber))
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

    private func threadTitle(_ facts: RecordingController.LiveMeetingFacts) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return LiveCheckValidation.title("Kleoth: \(meetingName(facts)) \(formatter.string(from: facts.startedAt))")
    }
}

struct LiveCheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
