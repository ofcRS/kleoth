import Foundation
import KleothCore

/// One meeting's checks (live-check design §3.4–§3.6): what each press
/// sends, the meeting's T3 thread, and `live-help.json`. The app's controller
/// and the `livecheck` probe both drive this, so the probe measures the
/// app's path.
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
    /// app), or lines given as text (the probe's `--text`).
    public enum Source: Sendable {
        case tail(LiveTail, LiveTailTranscriber)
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
    public let threadName: String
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

    /// `threadId`: an existing thread to continue (the probe's `--thread`);
    /// the app always starts with none.
    public init(threadName: String, startedAt: Date, timeZone: TimeZone = .current, meetingDir: URL?, threadId: String? = nil) {
        self.threadName = threadName
        self.startedAt = startedAt
        self.timeZone = timeZone
        self.threadId = threadId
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
        LiveCheckValidation.threadTitle(name: threadName, startedAt: startedAt, timeZone: timeZone, part: threads.count + 1)
    }

    /// A press: the words since the last check (or the window), then the
    /// agent. `stage` is told when the ask begins.
    public func check(_ source: Source, press: Press, stage: @escaping @Sendable (Stage) async -> Void) async throws -> Outcome {
        await acquire()
        defer { release() }
        use(press.settings.connection)
        pending = nil
        try Task.checkCancellation()
        await adoptUnconfirmedStart(press)
        try Task.checkCancellation()

        let now: Double
        switch source {
        case let .tail(tail, _): now = tail.now
        case let .lines(_, at): now = at
        }
        let plan = ledger.plan(now: now, windowSeconds: Double(press.settings.windowSeconds))

        // The SSH connection comes up while Scribe works (≈ 2.7 s saved
        // when the master is cold; nothing when it is warm). Left to finish
        // on its own (`ssh … true`, bounded): the ask joins the master it
        // makes, or makes one itself.
        let remote = press.agent.remote
        Task { await remote.warm(timeout: TimeInterval(LiveCheckRemote.connectTimeout + 2)) }

        var transcription: LiveTailTranscript?
        var lines: [LiveCheckLine]
        switch source {
        case let .lines(given, _):
            lines = given.filter { $0.start >= plan.keepFrom - 0.001 && $0.start < plan.audioEnd }
        case let .tail(tail, transcriber):
            if plan.hasNewAudio {
                let snapshot = tail.snapshot(from: plan.audioStart, to: plan.audioEnd)
                do {
                    let result = try await transcriber.transcribe(snapshot, keepFrom: plan.keepFrom)
                    transcription = result
                    lines = result.lines
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    let reason = "Transcription failed. \(Self.describe(error))"
                    let entry = makeEntry(plan: plan, transcription: nil, characters: 0, outcome: "transcription_failed", error: reason, isRetry: false)
                    append(entry)
                    throw Failure(reason: reason, canRetry: true, entry: entry)
                }
            } else {
                lines = []
            }
        }
        try Task.checkCancellation()
        if let appendedLine { lines.append(appendedLine) }
        let question = LiveCheckQuestion(
            number: plan.number, now: plan.audioEnd, newFrom: plan.keepFrom, continues: plan.continues, lines: lines
        )
        await stage(.asking)
        return try await ask(Pending(plan: plan, question: question, transcription: transcription), press: press, isRetry: false)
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
    /// pending question. The old thread stays in `threads` and the record.
    private func use(_ new: LiveCheckSettings.Connection) {
        defer { connection = new }
        guard let old = connection, old != new else { return }
        threadId = nil
        ledger = LiveCheckLedger()
        pending = nil
        unconfirmedStart = nil
        adoptedForNextEntry = false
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
        var message = startsThread
            ? LiveCheckPrompt.seed(meeting: press.meeting, question: question.question)
            : LiveCheckPrompt.followUp(question.question)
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
                plan: question.plan, transcription: question.transcription, characters: message.count,
                outcome: "answered", error: nil, isRetry: isRetry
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
                plan: question.plan, transcription: question.transcription, characters: message.count,
                outcome: Self.outcome(failure.reason), error: failure.reason.description, isRetry: isRetry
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
                plan: question.plan, transcription: question.transcription, characters: message.count,
                outcome: "cancelled", error: nil, isRetry: isRetry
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

    /// The agent stopped to ask the user something (exit 2). Anything sent
    /// to that thread now would be read as the answer, so the meeting leaves
    /// it to the user: no Retry, and the next press starts a new thread
    /// (seeded with the window again) instead of writing into this one.
    private func park() {
        threadId = nil
        ledger = LiveCheckLedger()
        pending = nil
        unconfirmedStart = nil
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
        plan: LiveCheckLedger.Plan, transcription: LiveTailTranscript?, characters: Int,
        outcome: String, error: String?, isRetry: Bool
    ) -> LiveCheckEntry {
        LiveCheckEntry(
            askedAt: LiveCheckRecordStore.timestamp(Date()),
            number: plan.number,
            windowStart: Self.round(plan.audioStart),
            windowEnd: Self.round(plan.audioEnd),
            newFrom: Self.round(plan.keepFrom),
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
