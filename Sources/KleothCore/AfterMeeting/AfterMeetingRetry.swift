import Foundation

/// What one attempt of an action came to (design §4, §10).
public enum AfterMeetingOutcome: Sendable, Equatable {
    /// Finished; `detail` is the one line the page shows ("HTTP 204").
    case done(String?)
    /// Worth trying again later (a timeout, exit 75, HTTP 503, a missing folder).
    case transient(String)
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

    /// `entry` (whose `attempts` already counts the attempt that produced
    /// `outcome`) after that outcome, at `now`.
    public static func apply(_ outcome: AfterMeetingOutcome, to entry: AfterMeetingEntry, now: Date) -> AfterMeetingEntry {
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
        case .transient(let line):
            let attempts = max(entry.attempts, 1)
            if attempts >= maximumAttempts {
                entry.state = .failed
                entry.finishedAt = now
                entry.lastError = AfterMeetingText.line("\(AfterMeetingText.line(line, limit: AfterMeetingText.lineLimit - 40)) (gave up after \(attempts) attempts)")
            } else {
                entry.state = .pending
                entry.finishedAt = nil
                entry.lastError = AfterMeetingText.line(line)
                entry.nextAttemptAt = now.addingTimeInterval(delays[attempts - 1])
            }
        }
        return entry
    }
}

/// What to run, and when (design §2). Pure: the app and the CLI decide with it.
public enum AfterMeetingPlan {
    /// The actions a freshly written summary starts: every action that is on
    /// and has never run in this meeting (any entry, whatever its state,
    /// means it ran or is waiting — a re-summarize starts nothing again).
    public static func automatic(enabled: [AfterMeetingAction], record: AfterMeetingRecord) -> [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter { enabled.contains($0) && record[$0] == nil }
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
        let previous = record[action]
        return AfterMeetingEntry(
            state: .pending, trigger: trigger, attempts: 0, queuedAt: now,
            reminders: previous?.reminders, noteFile: previous?.noteFile, noteHash: previous?.noteHash
        )
    }
}
