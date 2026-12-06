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
    public let store = AfterMeetingStore()

    public init(
        settings: AfterMeetingSettings,
        userName: String = "",
        runner: any ProcessRunner = FoundationProcessRunner(),
        transport: any HTTPTransport = AfterMeetingWebhook.transport,
        reminders: (any RemindersBackend)? = nil,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.userName = userName
        self.runner = runner
        self.transport = transport
        self.reminders = reminders
        self.inheritedEnvironment = inheritedEnvironment
        self.now = now
    }

    /// Starts a round of `action` in `dir` and writes it, before anything
    /// runs. An automatic start happens only when the action never ran there
    /// (nil otherwise); by hand always starts a new round. Throws when the
    /// record cannot be written (the folder is gone).
    @discardableResult
    public func begin(_ action: AfterMeetingAction, in dir: URL, trigger: AfterMeetingEntry.Trigger) throws -> AfterMeetingEntry? {
        let record = store.load(in: dir)
        if trigger == .automatic, record[action] != nil { return nil }
        let entry = AfterMeetingPlan.newRound(of: action, in: record, trigger: trigger, now: now())
        try store.save(entry, for: action, in: dir)
        return entry
    }

    /// One attempt of `action`'s pending round in `dir`: counts it on disk
    /// first (a crash mid-run still counts), runs, applies the retry table and
    /// writes the result. Nil when nothing was pending there, or the meeting
    /// folder is gone.
    public func attempt(_ action: AfterMeetingAction, in dir: URL) async -> AfterMeetingEntry? {
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        guard var entry = store.load(in: dir)[action], entry.state == .pending else { return nil }
        entry.attempts += 1
        entry.lastAttemptAt = now()
        entry.nextAttemptAt = nil
        do { try store.save(entry, for: action, in: dir) } catch { return nil }

        let outcome: AfterMeetingOutcome
        do {
            let meeting = try AfterMeetingMeeting.load(from: dir)
            outcome = await perform(action, on: meeting, entry: &entry, dir: dir)
        } catch AfterMeetingMeeting.LoadError.missing {
            return nil
        } catch {
            outcome = .permanent(String(describing: error))
        }
        entry = AfterMeetingRetry.apply(outcome, to: entry, now: now())
        try? store.save(entry, for: action, in: dir)
        return entry
    }

    // MARK: - Private

    private func perform(
        _ action: AfterMeetingAction, on meeting: AfterMeetingMeeting, entry: inout AfterMeetingEntry, dir: URL
    ) async -> AfterMeetingOutcome {
        switch action {
        case .command:
            return await AfterMeetingCommand.run(
                settings.commandURL, on: meeting, timeoutSeconds: settings.commandTimeoutSeconds,
                attempt: entry.attempts, isTest: false, runner: runner, inherited: inheritedEnvironment)
        case .notes:
            let result = AfterMeetingNote.write(meeting, settings: settings,
                                                previousFile: entry.noteFile, previousHash: entry.noteHash)
            if let file = result.noteFile {
                entry.noteFile = file
                entry.noteHash = result.noteHash
            }
            return result.outcome
        case .webhook:
            return await AfterMeetingWebhook.send(meeting, settings: settings, queuedAt: entry.queuedAt,
                                                  transport: transport, now: now())
        case .reminders:
            guard let reminders else {
                return .permanent("Reminders run in the Kleoth app only: it holds the access to them.")
            }
            let box = EntryBox(entry)
            let store = self.store
            let outcome = await AfterMeetingReminders.sync(
                meeting: meeting, settings: settings, userName: userName,
                existing: entry.reminders ?? [], backend: reminders,
                made: { link in
                    // Saved as each one is made: a failure part-way keeps them.
                    let updated = box.append(link)
                    try? store.save(updated, for: .reminders, in: dir)
                })
            entry = box.entry
            return outcome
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
