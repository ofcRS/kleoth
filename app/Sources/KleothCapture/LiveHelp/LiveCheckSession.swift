import Foundation
import KleothCore

/// One meeting's checks (live-check design §3.4–§3.6, §11): what each press
/// sends, the meeting's T3 thread, the preparation that can start it, the
/// background transcription that keeps the meeting's text, and
/// `live-help.json`. The app's controller and the `livecheck` probe both
/// drive this, so the probe measures the app's path.
///
/// One session per meeting, the only writer of its `live-help.json`. Presses
/// run one at a time, in order: a press (or Retry) waits for the one before
/// it to finish, so a request that was closed and is still unwinding can
/// never change the state the next one works from.
///
/// The thread belongs to the connection settings (``LiveCheckSettings/Connection``):
/// a press with other ones starts a new thread, and the old one stays in the
/// record. The window, the deadline and the meeting facts (the context file
/// included) are read from each press.
public actor LiveCheckSession {
    /// What a press reads fresh.
    public struct Press: Sendable {
        public var settings: LiveCheckSettings
        /// The meeting as the seed describes it, the context file read at this press.
        public var meeting: LiveCheckMeeting
        /// The agent for `settings.connection`.
        public var agent: T3Agent

        public init(settings: LiveCheckSettings, meeting: LiveCheckMeeting, agent: T3Agent) {
            self.settings = settings
            self.meeting = meeting
            self.agent = agent
        }
    }

    public enum Stage: Sendable, Equatable {
        case transcribing
        /// The words are in, but the preparation is still running: t3 would
        /// run this press's message after it anyway (§11).
        case waitingForPreparation
        case asking
    }

    public struct Outcome: Sendable {
        public var answer: LiveCheckAnswer
        public var threadId: String
        public var entry: LiveCheckEntry
        /// The message as sent (the probe prints it).
        public var message: String
    }

    /// A press that got no answer, in the card's words.
    public struct Failure: Error, Sendable, CustomStringConvertible {
        public var reason: String
        public var canRetry: Bool
        public var entry: LiveCheckEntry?
        public var description: String { reason }
    }

    /// Where the words come from: the meeting's tail through Scribe (the
    /// app; `now` = the tail's own clock unless given, as the probe does), or
    /// lines given as text (the probe's `--text`; never background).
    public enum Source: Sendable {
        case tail(LiveTail, any LiveCheckTranscribing, now: Double? = nil)
        case lines([LiveCheckLine], now: Double)
    }

    /// A thread made before the meeting started by more than this is never
    /// adopted; the margin covers the VM's clock running behind the Mac's.
    public static let clockSkewSeconds: TimeInterval = 60

    /// The probe's `--ask`: one more line at the press's moment, after the
    /// transcript, so a probe controls which question is marked. Never set
    /// by the app.
    public var appendedLine: LiveCheckLine?

    public func setAppendedLine(_ line: LiveCheckLine?) {
        appendedLine = line
    }

    /// The meeting's name in its thread titles (``LiveCheckValidation/threadTitle(name:startedAt:timeZone:part:)``).
    public private(set) var threadName: String
    public let startedAt: Date
    public let timeZone: TimeZone
    private let record: LiveCheckRecordStore?

    /// The connection the current thread and ledger belong to; nil before the first press.
    public private(set) var connection: LiveCheckSettings.Connection?
    public private(set) var ledger = LiveCheckLedger()
    public private(set) var threadId: String?
    /// Every thread this meeting reached, oldest first: parked and
    /// left-behind ones too, so a lookup never adopts one of them again.
    public private(set) var threads: [String] = []

    /// The question a failed ask left, for Retry: resent as it was, so a
    /// retry costs no second transcription.
    private struct Pending {
        var plan: LiveCheckLedger.Plan
        var question: LiveCheckQuestion
        var transcription: LiveTailTranscript?
        var gapSeconds: Double?
    }
    private var pending: Pending?

    /// A start whose thread id never came back (the card closed, or the
    /// deadline passed before t3 printed it). Killing ssh does not stop t3
    /// on the far side, so the thread may exist: the next start looks it up
    /// by its exact title first and continues it.
    private struct UnconfirmedStart {
        var plan: LiveCheckLedger.Plan
        var title: String
    }
    private var unconfirmedStart: UnconfirmedStart?
    /// The next entry reports a thread adopted by that lookup.
    private var adoptedForNextEntry = false

    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    // MARK: Preparation state (§11)

    /// The thread the preparation started and the meeting now uses.
    public private(set) var preparedThread: String?
    private var preparationTask: Task<LiveCheckEntry, Never>?
    private var preparationConnection: LiveCheckSettings.Connection?
    private var preparationTried = false
    /// A press stopped waiting for the preparation, or the connection
    /// changed under it: whatever it makes is recorded, never used.
    private var preparationSuperseded = false
    /// Thread titles kept for a preparation whose thread may exist on the VM
    /// without Kleoth knowing its id (cancelled, timed out and not found, or
    /// superseded while running): the next start takes the part after it,
    /// never the same title.
    private var reservedParts = 0
    private var preparationReservedPart = false
    private var preparationWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var pressesBegun = 0
    private var preparationStarted: ContinuousClock.Instant?
    /// How long a preparation may have run before a press stops waiting
    /// for it (``LiveCheckPreparation/patienceSeconds``). Tests shorten it.
    private let preparationPatience: TimeInterval

    // MARK: Background state (§11)

    /// The meeting's text so far; nil while background transcription is off.
    public private(set) var heard: LiveCheckHeard?
    private var backgroundLoop: Task<Void, Never>?
    private var chunkTranscription: Task<LiveTailTranscript, Error>?
    /// Bumped by a press (which transcribes the span itself) and by the
    /// stop: a chunk that finishes after either is dropped.
    private var chunkGeneration = 0
    private var chunkFailures = 0
    /// After a failed chunk, none before this (meeting clock).
    private var chunkNotBefore = 0.0
    private var chunkCount = 0
    /// A press is transcribing: no chunk starts meanwhile (it would cover
    /// the same span).
    private var pressTranscribing = false
    /// The background was stopped (the meeting ended, or the switch or the
    /// feature went off): no chunk ever starts again in this session.
    private var backgroundStopped = false
    /// Asked before each chunk: whether a press could happen now (the app:
    /// `LiveCheckSettings.readyForPresses`). nil = always (the probe, tests).
    private var backgroundGate: (@Sendable () async -> Bool)?

    /// `threadId`: an existing thread to continue (the probe's `--thread`);
    /// the app always starts with none.
    public init(
        threadName: String, startedAt: Date, timeZone: TimeZone = .current, meetingDir: URL?, threadId: String? = nil,
        preparationPatience: TimeInterval = LiveCheckPreparation.patienceSeconds
    ) {
        self.threadName = threadName
        self.startedAt = startedAt
        self.timeZone = timeZone
        self.threadId = threadId
        self.preparationPatience = preparationPatience
        if let threadId { threads = [threadId] }
        record = meetingDir.map { LiveCheckRecordStore(meetingDir: $0) }
    }

    /// Whether Retry can go straight to asking: a question is in hand and
    /// the connection is still the one it was meant for.
    public func canResend(on connection: LiveCheckSettings.Connection) -> Bool {
        pending != nil && self.connection == connection
    }

    /// The title the meeting's next new thread gets.
    var nextThreadTitle: String {
        LiveCheckValidation.threadTitle(
            name: threadName, startedAt: startedAt, timeZone: timeZone, part: threads.count + reservedParts + 1
        )
    }

    /// A better name for the meeting (the call app named it in its window,
    /// the calendar answered): taken only while no thread title has been
    /// used, so a lookup by title still finds what this meeting started.
    /// Each press and the preparation pass their meeting's title.
    public func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, threads.isEmpty, threadId == nil, unconfirmedStart == nil, !preparationTried, reservedParts == 0 else { return }
        threadName = trimmed
    }

    /// A press: the words since the last check (or the window), then the
    /// agent. `stage` is told when the ask begins.
    public func check(_ source: Source, press: Press, stage: @escaping @Sendable (Stage) async -> Void) async throws -> Outcome {
        await acquire()
        defer { release() }
        rename(press.meeting.title)
        pressesBegun += 1
        use(press.settings.connection)
        pending = nil
        try Task.checkCancellation()
        await adoptUnconfirmedStart(press)
        try Task.checkCancellation()

        let now: Double
        let background: Bool
        var oldestHeld = 0.0
        switch source {
        case let .tail(tail, _, at):
            now = at ?? tail.now
            // Once the meeting's text is kept (background on, or switched off
            // since), a press continues it: bounded by what the ring holds,
            // never by the window (§11).
            background = heard != nil
            oldestHeld = LiveCheckChunking.oldestHeld(now: now, ringSeconds: Double(tail.seconds))
        case let .lines(_, at):
            now = at
            background = false
        }
        if background {
            // The press transcribes whatever the background has not
            // reached: a chunk in flight covers part of that, so it goes.
            chunkGeneration += 1
            chunkTranscription?.cancel()
        }
        let plan = background
            ? ledger.plan(now: now, oldestHeld: oldestHeld, heardThrough: heard?.through ?? 0)
            : ledger.plan(now: now, windowSeconds: Double(press.settings.windowSeconds))

        // The SSH connection comes up while Scribe works (≈ 2.7 s saved
        // when the master is cold; nothing when it is warm). Left to finish
        // on its own (`ssh … true`, bounded): the ask joins the master it
        // makes, or makes one itself.
        let remote = press.agent.remote
        Task { await remote.warm(timeout: TimeInterval(LiveCheckRemote.connectTimeout + 2)) }

        var transcription: LiveTailTranscript?
        var lines: [LiveCheckLine]
        var gaps: [LiveCheckGap] = []
        var gapSeconds: Double?
        switch source {
        case let .lines(given, _):
            lines = given.filter { $0.start >= plan.keepFrom - 0.001 && $0.start < plan.audioEnd }
        case let .tail(tail, transcriber, _):
            if plan.hasNewAudio {
                let snapshot = tail.snapshot(from: plan.audioStart, to: plan.audioEnd)
                pressTranscribing = true
                defer { pressTranscribing = false }
                do {
                    transcription = try await transcriber.transcribe(snapshot, keepFrom: plan.keepFrom)
                } catch let billed as LiveTailCancelled {
                    throw cancelled(plan: plan, transcription: nil, billed: billed)
                } catch {
                    if Task.isCancelled || DictationTranscription.isCancellation(error) {
                        throw cancelled(plan: plan, transcription: nil)
                    }
                    let reason = "Transcription failed. \(Self.describe(error))"
                    let entry = makeEntry(plan: plan, transcription: nil, message: nil, outcome: "transcription_failed", error: reason, isRetry: false)
                    append(entry)
                    throw Failure(reason: reason, canRetry: true, entry: entry)
                }
            }
            if background, var held = heard {
                // Everything the thread has not had, word by word: what the
                // background holds from there, then this press's own words up
                // to the press (a word the last press already sent, heard
                // again in the overlap, is left out; the rest of its line is
                // not). Only words that start before the press's end: the
                // ledger moves to that end, so a word after it (held after
                // the lagging lane's clock stepped back) goes with the next
                // press, once. The session keeps the part that is safe to
                // continue from: the words before the transcription's safe end.
                let earlier = held.words(from: plan.messageFrom, before: plan.audioEnd)
                let fresh = (transcription?.words ?? []).filter { $0.start >= plan.messageFrom && $0.start < plan.audioEnd }
                let gapsBefore = held.gaps.reduce(0) { $0 + $1.seconds }
                if let transcription {
                    // Audio the ring lost before the press: Scribe failed (the
                    // last chunk did), or the background was off or held.
                    held.append(
                        transcription.words, from: plan.keepFrom, through: max(plan.keepFrom, transcription.committedEnd),
                        gapCause: chunkFailures > 0 ? .failed : .off
                    )
                }
                let lost = held.gaps.reduce(0) { $0 + $1.seconds } - gapsBefore
                gapSeconds = lost > 0 ? Self.round(lost) : nil
                heard = held
                gaps = held.gaps(from: plan.messageFrom)
                lines = LiveCheckTranscript.lines(earlier + fresh)
            } else {
                lines = transcription?.lines ?? []
            }
        }
        if Task.isCancelled { throw cancelled(plan: plan, transcription: transcription, gapSeconds: gapSeconds) }
        if let appendedLine { lines.append(appendedLine) }
        let question = LiveCheckQuestion(
            number: plan.number, now: plan.audioEnd, newFrom: plan.messageFrom, continues: plan.continues, lines: lines, gaps: gaps
        )
        do {
            try await waitForPreparation(press: press, stage: stage)
        } catch {
            throw cancelled(plan: plan, transcription: transcription, gapSeconds: gapSeconds)
        }
        await stage(.asking)
        return try await ask(
            Pending(plan: plan, question: question, transcription: transcription, gapSeconds: gapSeconds), press: press, isRetry: false
        )
    }

    /// Resends the question the last failed ask left.
    public func retry(press: Press, stage: @escaping @Sendable (Stage) async -> Void) async throws -> Outcome {
        await acquire()
        defer { release() }
        use(press.settings.connection)
        guard let pending else {
            throw Failure(reason: "Nothing to ask again: press the shortcut for a new check.", canRetry: false, entry: nil)
        }
        await adoptUnconfirmedStart(press)
        try Task.checkCancellation()
        await stage(.asking)
        return try await ask(pending, press: press, isRetry: true)
    }

    // MARK: - Thread

    /// Moves the meeting onto `new` connection settings. The first press only
    /// records them (a `--thread` given to the probe stays); a change starts
    /// over: no thread, a fresh ledger (the new thread has seen nothing), no
    /// pending question. The old thread stays in `threads` and the record; a
    /// preparation still running on the old ones is never used.
    private func use(_ new: LiveCheckSettings.Connection) {
        defer { connection = new }
        guard let old = connection, old != new else { return }
        threadId = nil
        ledger = LiveCheckLedger()
        pending = nil
        unconfirmedStart = nil
        adoptedForNextEntry = false
        if preparationTask != nil { supersedePreparation() }
    }

    /// Before a start: the thread a killed start may have made, found by its
    /// exact title, created during this meeting, not one this meeting already
    /// knows. Its first message reached it, so the ledger counts that window
    /// as sent. None found = a new thread.
    private func adoptUnconfirmedStart(_ press: Press) async {
        guard threadId == nil, let unconfirmed = unconfirmedStart, !Task.isCancelled else { return }
        let found = await press.agent.findThread(
            project: press.settings.project, title: unconfirmed.title,
            createdAtOrAfter: startedAt.addingTimeInterval(-Self.clockSkewSeconds),
            excluding: Set(threads), timeout: 15
        )
        // A lookup cut short by a close proves nothing: the next press looks again.
        if Task.isCancelled { return }
        unconfirmedStart = nil
        guard let found else { return }
        threadId = found
        threads.append(found)
        ledger.commit(unconfirmed.plan)
        adoptedForNextEntry = true
    }

    private func ask(_ question: Pending, press: Press, isRetry: Bool) async throws -> Outcome {
        let settings = press.settings
        let startsThread = threadId == nil
        let title = nextThreadTitle
        let built = startsThread
            ? LiveCheckPrompt.seedMessage(meeting: press.meeting, question: question.question)
            : LiveCheckPrompt.followUpMessage(question.question)
        var message = built.text
        if isRetry, !startsThread {
            message = "(Asked again: the last attempt got no answer through to Kleoth.)\n\n" + message
        }
        let adopted = adoptedForNextEntry
        adoptedForNextEntry = false
        do {
            let answer = try await press.agent.ask(
                message: message,
                thread: threadId,
                start: (settings.project, title, settings.provider.nilIfEmpty, settings.model.nilIfEmpty),
                timeout: TimeInterval(settings.deadlineSeconds)
            )
            noteThread(answer.threadId)
            ledger.commit(question.plan)
            pending = nil
            let parsed = LiveCheckAnswer(reply: answer.reply)
            var entry = makeEntry(
                plan: question.plan, transcription: question.transcription, message: built, characters: message.count,
                outcome: "answered", error: nil, isRetry: isRetry, gapSeconds: question.gapSeconds
            )
            entry.agentSeconds = Self.round(answer.seconds)
            entry.exitStatus = Int(answer.exitStatus)
            entry.answer = answer.reply
            entry.startedThread = startsThread
            entry.threadId = answer.threadId
            entry.adoptedThread = adopted ? true : nil
            append(entry)
            return Outcome(answer: parsed, threadId: answer.threadId, entry: entry, message: message)
        } catch let failure as T3Agent.Failure {
            if threadId == nil, let made = failure.threadId { noteThread(made) }
            if threadId == nil, startsThread, case .timedOut = failure.reason, !Task.isCancelled {
                // The start may have made its thread before the deadline:
                // adopt it now, or the next start looks again.
                if let found = await press.agent.findThread(
                    project: settings.project, title: title,
                    createdAtOrAfter: startedAt.addingTimeInterval(-Self.clockSkewSeconds),
                    excluding: Set(threads), timeout: 15
                ) {
                    noteThread(found)
                } else {
                    unconfirmedStart = UnconfirmedStart(plan: question.plan, title: title)
                }
            }
            pending = failure.reason.isRetryable ? question : nil
            var entry = makeEntry(
                plan: question.plan, transcription: question.transcription, message: built, characters: message.count,
                outcome: Self.outcome(failure.reason), error: failure.reason.description, isRetry: isRetry, gapSeconds: question.gapSeconds
            )
            entry.agentSeconds = Self.round(failure.seconds)
            entry.exitStatus = failure.exitStatus.map(Int.init)
            entry.startedThread = startsThread && threadId != nil
            entry.threadId = threadId
            entry.adoptedThread = adopted ? true : nil
            if case let .waitingForAnswer(reply) = failure.reason {
                entry.answer = reply
                park()
            }
            append(entry)
            throw Failure(reason: failure.reason.description, canRetry: failure.reason.isRetryable, entry: entry)
        } catch is CancellationError {
            // ssh is killed, but t3 goes on on the far side: a start may
            // still make its thread, which the next start then continues.
            pending = question
            if startsThread { unconfirmedStart = UnconfirmedStart(plan: question.plan, title: title) }
            var entry = makeEntry(
                plan: question.plan, transcription: question.transcription, message: built, characters: message.count,
                outcome: "cancelled", error: nil, isRetry: isRetry, gapSeconds: question.gapSeconds
            )
            entry.startedThread = false
            entry.threadId = threadId
            append(entry)
            throw CancellationError()
        }
    }

    /// The thread a reply or a failure named, as the meeting's current one.
    private func noteThread(_ id: String) {
        threadId = id
        if !threads.contains(id) { threads.append(id) }
    }

    /// A thread this meeting made but will not use (a failed or superseded
    /// preparation's): listed, so titles move on and no lookup adopts it.
    private func noteUnusedThread(_ id: String) {
        if !threads.contains(id) { threads.append(id) }
        if preparationReservedPart {
            preparationReservedPart = false
            reservedParts -= 1
        }
    }

    /// The agent stopped to ask the user something (exit 2). Anything sent
    /// to that thread now would be read as the answer, so the meeting leaves
    /// it to the user: no Retry, and the next press starts a new thread
    /// (seeded with the window again, or with the whole meeting when the
    /// background holds it) instead of writing into this one.
    private func park() {
        threadId = nil
        ledger = LiveCheckLedger()
        pending = nil
        unconfirmedStart = nil
    }

    // MARK: - Preparation (§11)

    /// Starts the meeting's thread before anyone asks: the seed's rules and
    /// the meeting, and what to read up on (or, with nothing to go on, to do
    /// little). Kleoth calls it ``LiveCheckPreparation/delaySeconds`` into
    /// the recording; `now` is that moment on the meeting clock. Skipped when
    /// a press came first, a thread exists already, or it ran before.
    /// Returns its record entry (nil when skipped) once the run is over.
    ///
    /// It never holds up a press for long: a press that comes in meanwhile
    /// transcribes as usual, then waits for the run (t3 would queue its
    /// message behind it anyway) until the run is
    /// ``LiveCheckPreparation/patienceSeconds`` old; past that it starts a
    /// thread of its own, as without preparation. Any failure leaves the
    /// next press to do exactly that.
    @discardableResult
    public func prepare(press: Press, now: Double) async -> LiveCheckEntry? {
        guard !preparationTried, pressesBegun == 0, threadId == nil, unconfirmedStart == nil else { return nil }
        rename(press.meeting.title)
        preparationTried = true
        use(press.settings.connection)
        let connection = press.settings.connection
        let settings = press.settings
        let title = nextThreadTitle
        let message = LiveCheckPrompt.preparation(meeting: press.meeting, now: now)
        let agent = press.agent
        let askedAt = LiveCheckRecordStore.timestamp(Date())
        preparationConnection = connection
        preparationStarted = .now
        let task = Task<LiveCheckEntry, Never> {
            let result: Result<T3Answer, any Error>
            do {
                result = .success(try await agent.ask(
                    message: message, thread: nil,
                    start: (settings.project, title, settings.provider.nilIfEmpty, settings.model.nilIfEmpty),
                    timeout: TimeInterval(settings.deadlineSeconds)
                ))
            } catch {
                result = .failure(error)
            }
            return await self.finishPreparation(
                result, title: title, characters: message.count, askedAt: askedAt, connection: connection, press: press
            )
        }
        preparationTask = task
        return await task.value
    }

    /// Whether a preparation is running.
    public var isPreparing: Bool { preparationTask != nil }

    private func finishPreparation(
        _ result: Result<T3Answer, any Error>, title: String, characters: Int, askedAt: String,
        connection: LiveCheckSettings.Connection, press: Press
    ) async -> LiveCheckEntry {
        let superseded = preparationSuperseded || connection != self.connection
        var entry = LiveCheckEntry(
            askedAt: askedAt, number: 0, windowStart: 0, windowEnd: 0, newFrom: 0, audioSeconds: 0,
            transcriptionCost: nil, transcriptionSeconds: nil, charactersSent: characters, agentSeconds: nil,
            exitStatus: nil, outcome: "answered", error: nil, answer: nil, startedThread: false, isRetry: false,
            kind: LiveCheckEntry.Kind.preparation
        )
        switch result {
        case let .success(answer):
            entry.agentSeconds = Self.round(answer.seconds)
            entry.exitStatus = Int(answer.exitStatus)
            entry.answer = answer.reply
            entry.threadId = answer.threadId
            entry.startedThread = true
            if superseded || threadId != nil {
                noteUnusedThread(answer.threadId)
                entry.error = "superseded"
            } else {
                noteThread(answer.threadId)
                preparedThread = answer.threadId
            }
        case let .failure(error):
            var lookUp = false
            if let failure = error as? T3Agent.Failure {
                entry.outcome = Self.outcome(failure.reason)
                entry.error = failure.reason.description
                entry.agentSeconds = Self.round(failure.seconds)
                entry.exitStatus = failure.exitStatus.map(Int.init)
                if case let .waitingForAnswer(reply) = failure.reason { entry.answer = reply }
                if let made = failure.threadId {
                    // Made but failed, or waiting for the user: never written
                    // into again; the first press starts a thread of its own.
                    noteUnusedThread(made)
                    entry.threadId = made
                    entry.startedThread = true
                } else if !Self.isLocal(failure.reason, exitStatus: failure.exitStatus) {
                    // The run may have made its thread without Kleoth getting
                    // its id (a dropped connection, a run that failed, a
                    // deadline): its title is kept, so no later lookup by
                    // title can take it for a press's own.
                    reservePreparationPart()
                    if case .timedOut = failure.reason { lookUp = true }
                }
            } else if error is CancellationError {
                entry.outcome = "cancelled"
                reservePreparationPart()
            } else {
                entry.outcome = "unreadable"
                entry.error = String(describing: error)
                reservePreparationPart()
            }
            if lookUp {
                // A press waiting for this run goes first (it starts its own
                // thread under the next title); then the run's thread is looked
                // up, and listed if found. Never used.
                endPreparation()
                if let found = await press.agent.findThread(
                    project: press.settings.project, title: title,
                    createdAtOrAfter: startedAt.addingTimeInterval(-Self.clockSkewSeconds),
                    excluding: Set(threads), timeout: 15
                ) {
                    noteUnusedThread(found)
                    entry.threadId = found
                }
            }
        }
        endPreparation()
        append(entry)
        return entry
    }

    /// The run is over: no press waits for it any longer.
    private func endPreparation() {
        preparationTask = nil
        for waiter in preparationWaiters.values { waiter.resume(returning: true) }
        preparationWaiters = [:]
    }

    /// A failure that never reached the far side: refused before ssh ran
    /// (an invalid value, a message over T3's limit), or no t3 there. No
    /// thread can exist, so no title is kept for it.
    static func isLocal(_ reason: T3Failure, exitStatus: Int32?) -> Bool {
        switch reason {
        case .notInstalled: return true
        case .refused: return exitStatus == nil
        default: return false
        }
    }

    private func reservePreparationPart() {
        guard !preparationReservedPart else { return }
        preparationReservedPart = true
        reservedParts += 1
    }

    /// The press waited long enough (or moved to other connection settings):
    /// it starts its own thread under the next title; the preparation's is
    /// listed when it comes back, never used.
    private func supersedePreparation() {
        guard !preparationSuperseded else { return }
        preparationSuperseded = true
        reservePreparationPart()
    }

    /// A press whose words are in, while the preparation still runs: it
    /// waits for the run (the card says so) until the run is
    /// `preparationPatience` old. Then the thread is the prepared one, or
    /// none: the press seeds its own.
    private func waitForPreparation(press: Press, stage: @escaping @Sendable (Stage) async -> Void) async throws {
        guard preparationTask != nil, !preparationSuperseded, threadId == nil,
              preparationConnection == press.settings.connection else { return }
        let elapsed = preparationStarted.map { Self.seconds($0.duration(to: .now)) } ?? 0
        let remaining = preparationPatience - elapsed
        if remaining > 0 {
            await stage(.waitingForPreparation)
            _ = await preparationEnded(within: remaining)
            try Task.checkCancellation()
        }
        if preparationTask != nil { supersedePreparation() }
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    /// true when the preparation ended within `seconds`; false on the time
    /// limit or when the waiting press is cancelled.
    private func preparationEnded(within seconds: TimeInterval) async -> Bool {
        guard preparationTask != nil else { return true }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            await self?.endWait(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                preparationWaiters[id] = continuation
            }
        } onCancel: {
            Task { await self.endWait(id) }
        }
    }

    private func endWait(_ id: UUID) {
        preparationWaiters.removeValue(forKey: id)?.resume(returning: false)
    }

    // MARK: - Background transcription (§11)

    /// Transcribes the meeting in closed chunks while it records, so the
    /// thread can get all of it and a press waits only for the minutes since
    /// the last chunk. One chunk at a time, at utility priority, off the
    /// capture's threads (the ring is only read). The loop holds the tail
    /// weakly: it ends when the recorder lets go of it at the stop, or at
    /// ``stopBackground()``, after which it never starts again. `gate` is
    /// asked before every chunk: no audio leaves while it says no (the app:
    /// whether a press could happen now).
    public func startBackground(
        tail: LiveTail, transcriber: any LiveCheckTranscribing, gate: (@Sendable () async -> Bool)? = nil
    ) {
        guard backgroundLoop == nil, !backgroundStopped else { return }
        backgroundGate = gate
        if heard == nil { heard = LiveCheckHeard() }
        backgroundLoop = Task(priority: .utility) { [weak self, weak tail] in
            while !Task.isCancelled {
                let wait: Double
                do {
                    guard let self, let current = tail else { break }
                    wait = await self.backgroundStep(tail: current, transcriber: transcriber, now: current.now).wait
                }
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
        }
    }

    /// The meeting stopped (or the feature or the switch went off): no more
    /// chunks, ever, in this session; one in flight is cancelled and its
    /// result dropped (recorded with what Scribe billed). The text stays: a
    /// later press still continues it, and a Retry resends.
    public func stopBackground() {
        backgroundStopped = true
        backgroundLoop?.cancel()
        backgroundLoop = nil
        chunkGeneration += 1
        chunkTranscription?.cancel()
        chunkTranscription = nil
    }

    /// Turns background transcription on for a session (the probe, the
    /// tests) without the loop: ``backgroundStep(tail:transcriber:now:)``
    /// is then driven by hand, asking `gate` (when given) before each chunk.
    public func enableBackgroundText(gate: (@Sendable () async -> Bool)? = nil) {
        if heard == nil { heard = LiveCheckHeard() }
        if let gate { backgroundGate = gate }
    }

    /// What one look at the tail did.
    public struct BackgroundStep: Sendable {
        /// Seconds until the next look (0: look again at once).
        public var wait: Double
        /// The chunk this look transcribed, as `live-help.json` has it.
        public var chunk: LiveCheckEntry?
    }

    /// One look at the tail at `now`: transcribes the next chunk when one is
    /// due (``LiveCheckChunking/nextSpan(through:now:oldestHeld:)``), cut at a
    /// pause, its text kept up to its safe end. The app's loop calls it with
    /// the tail's clock; the probe and the tests with their own.
    @discardableResult
    public func backgroundStep(tail: LiveTail, transcriber: any LiveCheckTranscribing, now: Double) async -> BackgroundStep {
        let tick = LiveCheckChunking.tickSeconds
        guard !backgroundStopped, !Task.isCancelled, heard != nil, !pressTranscribing else { return BackgroundStep(wait: tick) }
        if now < chunkNotBefore { return BackgroundStep(wait: min(tick, chunkNotBefore - now)) }
        let oldest = LiveCheckChunking.oldestHeld(now: now, ringSeconds: Double(tail.seconds))
        guard let due = heard, LiveCheckChunking.nextSpan(through: due.through, now: now, oldestHeld: oldest) != nil else {
            let through = heard?.through ?? 0
            return BackgroundStep(wait: min(tick, max(1, through + LiveCheckChunking.targetSeconds - now)))
        }
        // A chunk is due: only while a press could happen. The gate is asked
        // first, and everything read again after it (a press or the stop may
        // have come meanwhile).
        if let gate = backgroundGate, !(await gate()) { return BackgroundStep(wait: tick) }
        guard !backgroundStopped, !Task.isCancelled, let held = heard, !pressTranscribing,
              let span = LiveCheckChunking.nextSpan(through: held.through, now: now, oldestHeld: oldest)
        else { return BackgroundStep(wait: tick) }
        let generation = chunkGeneration
        let audioStart = span.gapFrom == nil ? max(0, span.start - LiveCheckLedger.overlapSeconds) : span.start
        // The 20 s to cut in first, then the chunk itself: one copy of it.
        let search = tail.snapshot(from: span.searchStart, to: span.searchEnd)
        let hop = LiveTailTranscriber.hopSeconds
        let cut = LiveCheckChunking.cut(
            mic: LiveCheckAudio.envelope(search.mic, hopSeconds: hop),
            system: LiveCheckAudio.envelope(search.system, hopSeconds: hop),
            hopSeconds: hop, from: search.start, floor: LiveTailTranscriber.speechHopRMS
        )
        let snapshot = tail.snapshot(from: audioStart, to: cut.at)
        let askedAt = LiveCheckRecordStore.timestamp(Date())
        let task = Task { try await transcriber.transcribe(snapshot, keepFrom: span.start) }
        chunkTranscription = task
        let result = await task.result
        if chunkTranscription == task { chunkTranscription = nil }
        chunkCount += 1
        var entry = LiveCheckEntry(
            askedAt: askedAt, number: chunkCount, windowStart: Self.round(snapshot.start),
            windowEnd: Self.round(snapshot.start + snapshot.duration), newFrom: Self.round(span.start),
            audioSeconds: 0, transcriptionCost: nil, transcriptionSeconds: nil, charactersSent: 0, agentSeconds: nil,
            exitStatus: nil, outcome: "transcribed", error: nil, answer: nil, startedThread: false, isRetry: false,
            kind: LiveCheckEntry.Kind.chunk
        )
        // A press took this span over meanwhile, or the background stopped:
        // the text is the press's. Still recorded, with what Scribe billed.
        if generation != chunkGeneration || heard?.through != held.through {
            switch result {
            case let .success(transcript):
                entry.outcome = "superseded"
                entry.audioSeconds = Self.round(transcript.billedSeconds)
                entry.transcriptionCost = LiveCheckRecordStore.cost(audioSeconds: transcript.billedSeconds)
                entry.transcriptionSeconds = Self.round(transcript.seconds)
            case let .failure(billed as LiveTailCancelled):
                // Cancelled after Scribe had the audio: billed all the same.
                entry.outcome = "cancelled"
                entry.audioSeconds = Self.round(billed.billedSeconds)
                entry.transcriptionCost = LiveCheckRecordStore.cost(audioSeconds: billed.billedSeconds)
                entry.transcriptionSeconds = Self.round(billed.seconds)
            case .failure:
                entry.outcome = "cancelled"
            }
            append(entry)
            return BackgroundStep(wait: 0, chunk: entry)
        }
        switch result {
        case let .success(transcript):
            // A chunk always moves the text on: one whose first word was cut
            // off (a degenerate span) keeps everything up to the cut instead
            // of asking Scribe for the same span again. A gap before it is
            // the failures' (the last chunk failed) or the gate's.
            let safe = transcript.committedEnd > span.start + 1
            heard?.append(
                transcript.words, from: span.start, through: safe ? transcript.committedEnd : cut.at,
                gapCause: chunkFailures > 0 ? .failed : .off
            )
            chunkFailures = 0
            entry.outcome = transcript.calls == 0 ? "silent" : "transcribed"
            entry.audioSeconds = Self.round(transcript.billedSeconds)
            entry.transcriptionCost = LiveCheckRecordStore.cost(audioSeconds: transcript.billedSeconds)
            entry.transcriptionSeconds = Self.round(transcript.seconds)
            entry.heardThrough = heard.map { Self.round($0.through) }
            entry.gapSeconds = span.gapFrom.map { Self.round(span.start - $0) }
        case let .failure(error):
            chunkFailures += 1
            chunkNotBefore = now + LiveCheckChunking.retryDelay(afterFailures: chunkFailures)
            entry.outcome = "transcription_failed"
            entry.error = "Transcription failed. \(Self.describe(error))"
            entry.heardThrough = Self.round(held.through)
        }
        append(entry)
        return BackgroundStep(wait: 0, chunk: entry)
    }

    // MARK: - One press at a time

    private func acquire() async {
        if running {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            running = true
        }
    }

    /// Hands the turn to the next waiter, or frees it.
    private func release() {
        if waiters.isEmpty {
            running = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // MARK: - Record

    private func makeEntry(
        plan: LiveCheckLedger.Plan, transcription: LiveTailTranscript?, message: LiveCheckMessage?, characters: Int = 0,
        outcome: String, error: String?, isRetry: Bool, gapSeconds: Double? = nil
    ) -> LiveCheckEntry {
        var entry = LiveCheckEntry(
            askedAt: LiveCheckRecordStore.timestamp(Date()),
            number: plan.number,
            windowStart: Self.round(plan.audioStart),
            windowEnd: Self.round(plan.audioEnd),
            newFrom: Self.round(plan.messageFrom),
            audioSeconds: Self.round(transcription?.billedSeconds ?? 0),
            transcriptionCost: transcription.map { LiveCheckRecordStore.cost(audioSeconds: $0.billedSeconds) },
            transcriptionSeconds: transcription.map { Self.round($0.seconds) },
            charactersSent: characters,
            agentSeconds: nil,
            exitStatus: nil,
            outcome: outcome,
            error: error,
            answer: nil,
            startedThread: false,
            isRetry: isRetry
        )
        entry.heardThrough = heard.map { Self.round($0.through) }
        entry.linesSent = message?.linesSent
        entry.cutBefore = message?.cutBefore.map(Self.round)
        entry.gapSeconds = gapSeconds
        return entry
    }

    /// A press closed after its plan was made (while transcribing, after
    /// it, or waiting for the preparation): recorded as cancelled, with what
    /// Scribe billed for it.
    private func cancelled(
        plan: LiveCheckLedger.Plan, transcription: LiveTailTranscript?, billed: LiveTailCancelled? = nil, gapSeconds: Double? = nil
    ) -> CancellationError {
        var entry = makeEntry(
            plan: plan, transcription: transcription, message: nil, outcome: "cancelled", error: nil, isRetry: false, gapSeconds: gapSeconds
        )
        if let billed {
            entry.audioSeconds = Self.round(billed.billedSeconds)
            entry.transcriptionCost = LiveCheckRecordStore.cost(audioSeconds: billed.billedSeconds)
            entry.transcriptionSeconds = Self.round(billed.seconds)
        }
        append(entry)
        return CancellationError()
    }

    /// Never fails a press: a record that can't be written is only missing.
    private func append(_ entry: LiveCheckEntry) {
        try? record?.append(entry)
    }

    static func outcome(_ reason: T3Failure) -> String {
        switch reason {
        case .unreachable: return "unreachable"
        case .notInstalled: return "not_installed"
        case .refused: return "refused"
        case .runFailed: return "run_failed"
        case .waitingForAnswer: return "waiting"
        case .unreadable: return "unreadable"
        case .timedOut: return "timed_out"
        }
    }

    static func round(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    /// The dictation retry's words for a Scribe failure (timeouts, network,
    /// HTTP status), so both features say the same thing.
    static func describe(_ error: any Error) -> String {
        let attempts = (error as? DictationTranscription.Failure)?.attempts ?? 1
        return DictationTranscription.summary(of: error, attempts: attempts).detail
    }

    // MARK: - Context file

    /// The user's context file (Settings): its text, capped, and its name.
    /// nil when unset, unreadable or empty — a press never fails for it.
    /// Read at each press, so an edit shows up in the next new thread.
    public static func contextFile(_ path: String) -> (text: String, name: String)? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // 4 bytes per character at most: enough for the prompt's own cap.
        guard let data = try? handle.read(upToCount: LiveCheckPrompt.contextFileLimit * 4), !data.isEmpty else { return nil }
        return (decodeUTF8Prefix(data), url.lastPathComponent)
    }

    /// The first bytes of a UTF-8 file as text: a cut that split a character
    /// backs off to the character before it (a sequence is at most 4 bytes);
    /// a file that isn't UTF-8 is decoded with replacement characters.
    static func decodeUTF8Prefix(_ data: Data) -> String {
        for drop in 0...3 where data.count > drop {
            if let text = String(data: data.dropLast(drop), encoding: .utf8) { return text }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
