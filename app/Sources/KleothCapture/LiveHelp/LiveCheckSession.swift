import Foundation
import KleothCore

/// One meeting's checks (live-check design §3.4–§3.6): what each press
/// sends, the meeting's T3 thread, and `live-help.json`. The app's controller
/// and the `livecheck` probe both drive this, so the probe measures the
/// app's path.
///
/// One press at a time is the caller's rule (``LiveCheckMachine``); the actor
/// only keeps the state consistent if one is cancelled midway.
public actor LiveCheckSession {
    public struct Configuration: Sendable {
        public var settings: LiveCheckSettings
        public var meeting: LiveCheckMeeting
        /// The T3 thread's title (cleaned by `LiveCheckValidation.title`).
        public var threadTitle: String

        public init(settings: LiveCheckSettings, meeting: LiveCheckMeeting, threadTitle: String) {
            self.settings = settings
            self.meeting = meeting
            self.threadTitle = threadTitle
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

    /// The probe's `--ask`: one more line at the press's moment, after the
    /// transcript, so a probe controls which question is marked. Never set
    /// by the app.
    public var appendedLine: LiveCheckLine?

    public func setAppendedLine(_ line: LiveCheckLine?) {
        appendedLine = line
    }

    public let configuration: Configuration
    private let agent: T3Agent
    private let record: LiveCheckRecordStore?
    public private(set) var ledger = LiveCheckLedger()
    public private(set) var threadId: String?

    /// The question a failed ask left, for Retry: resent as it was, so a
    /// retry costs no second transcription.
    private struct Pending {
        var plan: LiveCheckLedger.Plan
        var question: LiveCheckQuestion
        var transcription: LiveTailTranscript?
    }
    private var pending: Pending?

    /// `threadId`: an existing thread to continue (the probe's `--thread`);
    /// the app always starts with none.
    public init(configuration: Configuration, agent: T3Agent, meetingDir: URL?, threadId: String? = nil) {
        self.configuration = configuration
        self.agent = agent
        self.threadId = threadId
        record = meetingDir.map { LiveCheckRecordStore(meetingDir: $0) }
    }

    /// Whether Retry can go straight to asking (the words are already in hand).
    public var hasPendingQuestion: Bool { pending != nil }

    /// A press: the words since the last check (or the window), then the
    /// agent. `stage` is told when the ask begins.
    public func check(_ source: Source, stage: @escaping @Sendable (Stage) async -> Void) async throws -> Outcome {
        pending = nil
        let settings = configuration.settings
        let now: Double
        switch source {
        case let .tail(tail, _): now = tail.now
        case let .lines(_, at): now = at
        }
        let plan = ledger.plan(now: now, windowSeconds: Double(settings.windowSeconds))

        // The SSH connection comes up while Scribe works (≈ 2.7 s saved
        // when the master is cold; nothing when it is warm). Left to finish
        // on its own (`ssh … true`, bounded): the ask joins the master it
        // makes, or makes one itself.
        let remote = agent.remote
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
        return try await ask(Pending(plan: plan, question: question, transcription: transcription), isRetry: false)
    }

    /// Resends the question the last failed ask left.
    public func retry(stage: @escaping @Sendable (Stage) async -> Void) async throws -> Outcome {
        guard let pending else {
            throw Failure(reason: "Nothing to ask again: press the shortcut for a new check.", canRetry: false, entry: nil)
        }
        await stage(.asking)
        return try await ask(pending, isRetry: true)
    }

    private func ask(_ question: Pending, isRetry: Bool) async throws -> Outcome {
        let settings = configuration.settings
        let startsThread = threadId == nil
        var message = startsThread
            ? LiveCheckPrompt.seed(meeting: configuration.meeting, question: question.question)
            : LiveCheckPrompt.followUp(question.question)
        if isRetry, !startsThread {
            message = "(Asked again: the last attempt got no answer through to Kleoth.)\n\n" + message
        }
        do {
            let answer = try await agent.ask(
                message: message,
                thread: threadId,
                start: (settings.project, configuration.threadTitle, settings.provider.nilIfEmpty, settings.model.nilIfEmpty),
                timeout: TimeInterval(settings.deadlineSeconds)
            )
            threadId = answer.threadId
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
            append(entry)
            return Outcome(answer: parsed, threadId: answer.threadId, entry: entry, message: message)
        } catch let failure as T3Agent.Failure {
            if threadId == nil, let made = failure.threadId { threadId = made }
            if threadId == nil, startsThread, case .timedOut = failure.reason, !Task.isCancelled {
                // The start may have made its thread before the deadline:
                // adopt it, or the retry would start a second one.
                threadId = await agent.findThread(
                    project: settings.project, title: configuration.threadTitle,
                    createdAtOrAfter: configuration.meeting.startedAt.addingTimeInterval(-60), timeout: 15
                )
            }
            pending = failure.reason.isRetryable ? question : nil
            var entry = makeEntry(
                plan: question.plan, transcription: question.transcription, characters: message.count,
                outcome: Self.outcome(failure.reason), error: failure.reason.description, isRetry: isRetry
            )
            entry.agentSeconds = Self.round(failure.seconds)
            entry.exitStatus = failure.exitStatus.map(Int.init)
            entry.startedThread = startsThread && threadId != nil
            if case let .waitingForAnswer(reply) = failure.reason { entry.answer = reply }
            append(entry)
            throw Failure(reason: failure.reason.description, canRetry: failure.reason.isRetryable, entry: entry)
        } catch is CancellationError {
            pending = question
            var entry = makeEntry(
                plan: question.plan, transcription: question.transcription, characters: message.count,
                outcome: "cancelled", error: nil, isRetry: isRetry
            )
            entry.startedThread = false
            append(entry)
            throw CancellationError()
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

    /// Never fails a press: a record that can't be written is only logged by
    /// the caller's absence of it.
    private func append(_ entry: LiveCheckEntry) {
        try? record?.append(entry, threadId: threadId)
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
    /// nil when unset or unreadable — a press never fails for it.
    public static func contextFile(_ path: String) -> (text: String, name: String)? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // 4 bytes per character at most: enough for the prompt's own cap.
        guard let data = try? handle.read(upToCount: LiveCheckPrompt.contextFileLimit * 4),
              let text = String(data: data, encoding: .utf8) ?? String(data: data.dropLast(3), encoding: .utf8)
        else { return nil }
        return (text, url.lastPathComponent)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
