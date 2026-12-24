import Foundation

/// Runs one action once on one meeting and records it in `actions.json`
/// (design §2): the app's controller and `kleoth actions run` both go through
/// it. A nonisolated async API on a Sendable value, so the app's main actor
/// only awaits the outcome: file reads, the command and the network all run
/// off it.
public struct AfterMeetingEngine: Sendable {
    public var settings: AfterMeetingSettings
    /// The name set in Settings (`user_name`): the Reminders action's "mine".
    public var userName: String
    public var runner: any ProcessRunner
    public var transport: any HTTPTransport
    /// Nil where Reminders cannot run (the CLI: no access of its own).
    public var reminders: (any RemindersBackend)?
    /// The environment the command's few inherited variables come from.
    public var inheritedEnvironment: [String: String]
    public var now: @Sendable () -> Date
    /// The summary provider for "Your prompt", resolved when the action runs
    /// (it throws the `ProviderError` that says why there is none). Nil where
    /// none can be had.
    public var promptBackend: (@Sendable () async throws -> AfterMeetingPromptBackend)?
    /// How "Your agent" reaches T3 (Check that's connection); nil where none is set up.
    public var agentLink: AfterMeetingAgentLink?
    public let store = AfterMeetingStore()

    /// The longest a note write or a Reminders round may take before the
    /// attempt gives up and is tried again (review item 17): a hung file
    /// system or EventKit must not hold the worker, or Sparkle's relaunch.
    public var notesDeadline: TimeInterval = 60
    public var remindersDeadline: TimeInterval = 120

    public init(
        settings: AfterMeetingSettings,
        userName: String = "",
        runner: any ProcessRunner = AfterMeetingCommand.runner,
        transport: any HTTPTransport = AfterMeetingWebhook.transport,
        reminders: (any RemindersBackend)? = nil,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @Sendable () -> Date = { Date() },
        promptBackend: (@Sendable () async throws -> AfterMeetingPromptBackend)? = nil,
        agentLink: AfterMeetingAgentLink? = nil
    ) {
        self.settings = settings
        self.userName = userName
        self.runner = runner
        self.transport = transport
        self.reminders = reminders
        self.inheritedEnvironment = inheritedEnvironment
        self.now = now
        self.promptBackend = promptBackend
        self.agentLink = agentLink
    }

    /// What one call of ``run(_:in:retries:)`` came to.
    public enum Attempt: Sendable, Equatable {
        /// It ran (or was found exhausted and failed): the entry as recorded,
        /// and whether its outcome was a "later" (exit 75, a timeout, HTTP 503).
        case ran(AfterMeetingEntry, wouldRetry: Bool)
        /// Nothing of that action was pending there, or the folder is gone.
        case nothingPending
        /// Another process (the CLI, another copy of the app) is running an
        /// action on this meeting right now.
        case runningElsewhere
        /// The summary is from an earlier transcript (`MeetingStatus.outdatedSummary`):
        /// nothing ran and nothing was written, so a pending round waits as it
        /// is for a new summary.
        case waitsForSummary

        public var entry: AfterMeetingEntry? {
            if case .ran(let entry, _) = self { return entry }
            return nil
        }
    }

    /// Starts a round of `action` in `dir` and writes it, before anything
    /// runs. An automatic start happens only when the action never ran there
    /// (nil otherwise; an entry Kleoth cannot read counts as run); by hand
    /// always starts a new round. Throws when the record cannot be written
    /// (the folder is gone).
    @discardableResult
    public func begin(_ action: AfterMeetingAction, in dir: URL, trigger: AfterMeetingEntry.Trigger) throws -> AfterMeetingEntry? {
        try store.update(action, in: dir) { record in
            if trigger == .automatic, record.hasRun(action) { return nil }
            return AfterMeetingPlan.newRound(of: action, in: record, trigger: trigger, now: now())
        }
    }

    /// Dismisses `action`'s failure in `dir` (the meeting page): no History
    /// mark any more; the entry stays, so nothing starts again by itself.
    @discardableResult
    public func dismiss(_ action: AfterMeetingAction, in dir: URL) throws -> AfterMeetingEntry? {
        try store.update(action, in: dir) { record in
            guard var entry = record[action], entry.state == .failed else { return nil }
            entry.dismissedAt = now()
            return entry
        }
    }

    /// ``run(_:in:retries:)``'s entry; nil when nothing ran.
    public func attempt(_ action: AfterMeetingAction, in dir: URL) async -> AfterMeetingEntry? {
        await run(action, in: dir).entry
    }

    /// One attempt of `action`'s pending round in `dir`: counts it on disk
    /// first (a crash mid-run still counts), runs, applies the retry table and
    /// writes the result. Holds `.actions-run.lock` throughout, so a second
    /// process skips the meeting (`runningElsewhere`). A round whose counted
    /// attempts reached the cap is failed without running (review item 2).
    /// `retries: false` (the CLI) records a "later" as failed (review item 5).
    public func run(_ action: AfterMeetingAction, in dir: URL, retries: Bool = true) async -> Attempt {
        guard FileManager.default.fileExists(atPath: dir.path) else { return .nothingPending }
        var runLock: AfterMeetingLock?
        switch AfterMeetingLock.tryLock(dir.appendingPathComponent(AfterMeetingStore.runLockName)) {
        case .acquired(let lock): runLock = lock
        case .busy: return .runningElsewhere
        case .unavailable: break    // a folder Kleoth can't write: the record write decides
        }
        defer { runLock?.release() }
        guard let meeting = Self.current(dir) else { return .waitsForSummary }
        return await attemptHoldingRunLock(action, on: meeting, in: dir, retries: retries)
    }

    /// The meeting to send, or why it can't be read; nil when its summary is
    /// from an earlier transcript. The mark is read after the files: it is
    /// set before a new transcript is written.
    private static func current(_ dir: URL) -> Result<AfterMeetingMeeting, any Error>? {
        let meeting = Result { try AfterMeetingMeeting.load(from: dir) }
        return MeetingStatusStore().load(in: dir).outdatedSummary ? nil : meeting
    }

    /// `kleoth actions run`: a new round by hand and its one attempt, both
    /// under the run lock, so a meeting busy elsewhere gets no new round
    /// either (it would wait for the app, with the app's settings).
    public func runByHand(_ action: AfterMeetingAction, in dir: URL, retries: Bool) async throws -> Attempt {
        guard FileManager.default.fileExists(atPath: dir.path) else { return .nothingPending }
        var runLock: AfterMeetingLock?
        switch AfterMeetingLock.tryLock(dir.appendingPathComponent(AfterMeetingStore.runLockName)) {
        case .acquired(let lock): runLock = lock
        case .busy: return .runningElsewhere
        case .unavailable: break    // `begin` throws if the record can't be written either
        }
        defer { runLock?.release() }
        guard let meeting = Self.current(dir) else { return .waitsForSummary }
        try begin(action, in: dir, trigger: .byHand)
        return await attemptHoldingRunLock(action, on: meeting, in: dir, retries: retries)
    }

    private func attemptHoldingRunLock(_ action: AfterMeetingAction, on meeting: Result<AfterMeetingMeeting, any Error>,
                                       in dir: URL, retries: Bool) async -> Attempt {
        // Count the attempt (or fail an exhausted round), under the write lock.
        var exhausted = false
        // An earlier attempt of this round was counted and never recorded an
        // outcome (a quit, a crash, a force quit, a power cut mid-run): every
        // outcome either ends the round or, for a "later", sets
        // `nextAttemptAt`; only `newRound` (no attempts) and the count below
        // leave a pending entry without one (review §14 item 1).
        var interrupted = false
        let counted: AfterMeetingEntry?
        do {
            counted = try store.update(action, in: dir) { record in
                guard var entry = record[action], entry.state == .pending else { return nil }
                interrupted = entry.attempts > 0 && entry.nextAttemptAt == nil
                entry.nextAttemptAt = nil
                if AfterMeetingRetry.isExhausted(entry) {
                    exhausted = true
                    entry.state = .failed
                    entry.finishedAt = now()
                    entry.lastError = "Stopped after \(entry.attempts) attempts that did not finish (did Kleoth quit or crash while it ran?)."
                    return entry
                }
                entry.attempts += 1
                entry.lastAttemptAt = now()
                if action == .webhook, entry.deliveryId == nil { entry.deliveryId = UUID().uuidString.lowercased() }
                return entry
            }
        } catch {
            return .nothingPending
        }
        guard var entry = counted else { return .nothingPending }
        if exhausted { return .ran(entry, wouldRetry: false) }

        let outcome: AfterMeetingOutcome
        do {
            outcome = await perform(action, on: try meeting.get(), entry: &entry, dir: dir, interrupted: interrupted)
        } catch AfterMeetingMeeting.LoadError.missing {
            return .nothingPending
        } catch {
            outcome = .permanent(String(describing: error))
        }
        var wouldRetry = false
        if case .transient = outcome { wouldRetry = true }
        let result = AfterMeetingRetry.apply(outcome, to: entry, now: now(), retries: retries)
        // Written under the lock over what is there now. A new round started
        // meanwhile (Run again elsewhere) is kept, with what this one made.
        let written = (try? store.update(action, in: dir) { record in
            guard let current = record[action], current.queuedAt != result.queuedAt || current.trigger != result.trigger else {
                return result
            }
            var kept = current
            kept.reminders = result.reminders ?? current.reminders
            kept.noteFile = result.noteFile ?? current.noteFile
            kept.noteHash = result.noteHash ?? current.noteHash
            return kept
        }) ?? nil
        return .ran(written ?? result, wouldRetry: wouldRetry)
    }

    // MARK: - Private

    private func perform(
        _ action: AfterMeetingAction, on meeting: AfterMeetingMeeting, entry: inout AfterMeetingEntry, dir: URL,
        interrupted: Bool
    ) async -> AfterMeetingOutcome {
        switch action {
        case .command:
            return await AfterMeetingCommand.run(
                settings.commandPath, on: meeting, timeoutSeconds: settings.commandTimeoutSeconds,
                attempt: entry.attempts, isTest: false, runner: runner, inherited: inheritedEnvironment)
        case .notes:
            let settings = self.settings
            let (file, hash) = (entry.noteFile, entry.noteHash)
            let result: AfterMeetingNote.Result
            do {
                result = try await Self.offThread(seconds: notesDeadline) {
                    AfterMeetingNote.write(meeting, settings: settings, previousFile: file, previousHash: hash)
                }
            } catch {
                return .transient("Writing the note took longer than \(Int(notesDeadline)) s.")
            }
            if let file = result.noteFile {
                entry.noteFile = file
                entry.noteHash = result.noteHash
            }
            return result.outcome
        case .webhook:
            return await AfterMeetingWebhook.send(meeting, settings: settings,
                                                  deliveryId: entry.deliveryId ?? UUID().uuidString.lowercased(),
                                                  transport: transport, now: now())
        case .prompt:
            guard let promptBackend else { return .permanent("No AI provider available — open Settings → AI and Keys.") }
            let backend: AfterMeetingPromptBackend
            do {
                backend = try await promptBackend()
            } catch {
                return AfterMeetingPrompt.outcome(for: error)
            }
            return await AfterMeetingPrompt.run(meeting, settings: settings, backend: backend, dir: dir, now: now())
        case .agent:
            guard let agentLink else { return .permanent("Needs an SSH host") }
            return await AfterMeetingAgent.run(meeting, settings: settings, link: agentLink, entry: entry,
                                               interrupted: interrupted)
        case .reminders:
            guard let reminders else {
                return .permanent("Reminders run in the Kleoth app only: it holds the access to them.")
            }
            let box = EntryBox(entry)
            let store = self.store
            let (settings, userName) = (self.settings, self.userName)
            let existing = entry.reminders ?? []
            let outcome: AfterMeetingOutcome
            do {
                outcome = try await AfterMeetingReminders.withStop(seconds: remindersDeadline) { isStopped in
                    await AfterMeetingReminders.sync(
                        meeting: meeting, settings: settings, userName: userName,
                        existing: existing, backend: reminders, isStopped: isStopped,
                        made: { link in
                            // Saved as each one is made: a failure part-way keeps them.
                            let updated = box.append(link)
                            try store.update(.reminders, in: dir) { record in
                                guard var current = record[.reminders] else { return updated }
                                var links = current.reminders ?? []
                                if !links.contains(link) { links.append(link) }
                                current.reminders = links
                                return current
                            }
                        })
                }
            } catch {
                entry = box.entry
                return .transient(AfterMeetingReminders.noAnswer(within: remindersDeadline))
            }
            entry = box.entry
            return outcome
        }
    }

    /// `work` on a GCD thread, given up after `seconds` (the thread is left
    /// to finish: a blocking file call cannot be cancelled).
    static func offThread<T: Sendable>(seconds: TimeInterval, _ work: @escaping @Sendable () -> T) async throws -> T {
        try await withDeadline(seconds: seconds) {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
            }
        }
    }

    /// The reminders round's entry, appended to from the sync's callback.
    private final class EntryBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: AfterMeetingEntry

        init(_ entry: AfterMeetingEntry) { value = entry }

        var entry: AfterMeetingEntry { lock.withLock { value } }

        func append(_ link: ReminderLink) -> AfterMeetingEntry {
            lock.withLock {
                value.reminders = (value.reminders ?? []) + [link]
                return value
            }
        }
    }
}
