import Foundation

/// What one attempt of an action came to (design §4, §10).
public enum AfterMeetingOutcome: Sendable, Equatable {
    /// Finished; `detail` is the one line the page shows ("HTTP 204").
    case done(String?)
    /// Worth trying again later (a timeout, exit 75, HTTP 503, a missing
    /// folder); `retryAfter` is the receiver's own `Retry-After`, in seconds.
    case transient(String, retryAfter: TimeInterval? = nil)
    /// Will not get better by waiting (a bad path, no access, HTTP 404, exit 1).
    case permanent(String)
}

/// The retry table (design §4): six attempts, then failed.
public enum AfterMeetingRetry {
    /// The wait after attempt n (1-based) failed transiently: 1 min, 5 min,
    /// 30 min, 2 h, 6 h — about 8 h 36 min in all.
    public static let delays: [TimeInterval] = [60, 300, 1_800, 7_200, 21_600]

    /// Attempts in one round: the first, plus one per delay.
    public static var maximumAttempts: Int { delays.count + 1 }

    /// The note a "later" gets when nothing will retry it (`kleoth actions run`).
    public static let byHandNote = "not retried from the command line: run it again by hand"

    /// `entry` (whose `attempts` already counts the attempt that produced
    /// `outcome`) after that outcome, at `now`. Without `retries` (a run
    /// from the command line, which waits for nothing) a "later" is recorded
    /// as failed, so no retry is left for the app to run with its own
    /// settings (review item 5). A receiver's `Retry-After` is honoured, at
    /// least the table's wait and at most its longest (review item 7).
    public static func apply(_ outcome: AfterMeetingOutcome, to entry: AfterMeetingEntry, now: Date,
                             retries: Bool = true) -> AfterMeetingEntry {
        var entry = entry
        entry.nextAttemptAt = nil
        switch outcome {
        case .done(let detail):
            entry.state = .done
            entry.finishedAt = now
            entry.lastError = nil
            entry.detail = detail.map { AfterMeetingText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
        case .permanent(let line):
            entry.state = .failed
            entry.finishedAt = now
            entry.lastError = AfterMeetingText.line(line)
        case .transient(let line, let retryAfter):
            let attempts = max(entry.attempts, 1)
            let short = AfterMeetingText.line(line, limit: AfterMeetingText.lineLimit - 60)
            if !retries {
                entry.state = .failed
                entry.finishedAt = now
                entry.lastError = AfterMeetingText.line("\(short) (\(byHandNote))")
            } else if attempts >= maximumAttempts {
                entry.state = .failed
                entry.finishedAt = now
                entry.lastError = AfterMeetingText.line("\(short) (gave up after \(attempts) attempts)")
            } else {
                entry.state = .pending
                entry.finishedAt = nil
                entry.lastError = AfterMeetingText.line(line)
                entry.nextAttemptAt = now.addingTimeInterval(wait(afterAttempt: attempts, retryAfter: retryAfter))
            }
        }
        return entry
    }

    /// The wait after attempt `attempts` failed: the table's, or the
    /// receiver's `Retry-After` when longer, never past the table's longest.
    public static func wait(afterAttempt attempts: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let table = delays[min(max(attempts, 1), delays.count) - 1]
        guard let retryAfter, retryAfter.isFinite, retryAfter > table else { return table }
        return min(retryAfter, delays.last ?? table)
    }

    /// A pending round with this many attempts already counted is not run
    /// again: each of them started and never finished (a quit, a crash).
    public static func isExhausted(_ entry: AfterMeetingEntry) -> Bool {
        entry.attempts >= maximumAttempts
    }
}

/// What to run, and when (design §2). Pure: the app and the CLI decide with it.
public enum AfterMeetingPlan {
    /// The actions a freshly written summary starts: every action that is on
    /// and has never run in this meeting (any entry, whatever its state,
    /// means it ran or is waiting — a re-summarize starts nothing again).
    public static func automatic(enabled: [AfterMeetingAction], record: AfterMeetingRecord) -> [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter { enabled.contains($0) && !record.hasRun($0) }
    }

    /// The pending entries of actions that are on, each with when it is due
    /// (its `nextAttemptAt`, or now when it has none: queued and never run, or
    /// cut short by a quit), in due order, then run order.
    public static func due(record: AfterMeetingRecord, enabled: [AfterMeetingAction], now: Date) -> [(action: AfterMeetingAction, at: Date)] {
        let pending = AfterMeetingAction.runOrder.compactMap { action -> (action: AfterMeetingAction, at: Date)? in
            guard enabled.contains(action), let entry = record[action], entry.state == .pending else { return nil }
            return (action, entry.nextAttemptAt ?? now)
        }
        return pending.enumerated().sorted {
            $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset
        }.map(\.element)
    }

    /// A new round of `action` (an automatic start or a Run again): pending,
    /// no attempts, no error — keeping the action's idempotency data, so a
    /// Run again never makes a reminder twice or forgets the note it wrote.
    public static func newRound(of action: AfterMeetingAction, in record: AfterMeetingRecord, trigger: AfterMeetingEntry.Trigger, now: Date) -> AfterMeetingEntry {
        let previous = record[action] ?? record.unreadable[action]
        return AfterMeetingEntry(
            state: .pending, trigger: trigger, attempts: 0, queuedAt: now,
            reminders: previous?.reminders, noteFile: previous?.noteFile, noteHash: previous?.noteHash,
            deliveryId: action == .webhook ? UUID().uuidString.lowercased() : nil
        )
    }
}

/// One thing a new summary starts by itself.
public enum AfterSummaryStep: Sendable, Equatable {
    case cover(CoverEngine), action(AfterMeetingAction)

    /// "Cover by Codex"; an action's as in After this meeting.
    public var title: String {
        switch self {
        case .cover(.localServer): return "Cover by your local server"
        case .cover(let engine): return "Cover by \(engine.displayName)"
        case .action(let action): return action.title
        }
    }
}

extension AfterMeetingPlan {
    /// What a summary written now would start, for the page to say before the
    /// click: the cover, then in run order the actions of `enabled` (the ready
    /// ones) that never ran here and those still waiting, now or for a later
    /// try: they send the new summary. A round out of attempts is failed
    /// without running. `cover`: the engine, if a cover would be drawn by itself.
    public static func afterSummary(enabled: [AfterMeetingAction], record: AfterMeetingRecord, cover: CoverEngine?) -> [AfterSummaryStep] {
        let new = automatic(enabled: enabled, record: record)
        let waiting = due(record: record, enabled: enabled, now: .distantPast).map(\.action)
            .filter { record[$0].map { !AfterMeetingRetry.isExhausted($0) } ?? false }
        return (cover.map { [.cover($0)] } ?? [])
            + AfterMeetingAction.runOrder.filter { new.contains($0) || waiting.contains($0) }.map { .action($0) }
    }
}
