import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingRetryTests {
    let t0 = AfterMeetingFixture.start

    func entry(attempts: Int) -> AfterMeetingEntry {
        AfterMeetingEntry(trigger: .automatic, attempts: attempts, queuedAt: t0)
    }

    @Test func transientFailuresWaitLongerEachTime() {
        #expect(AfterMeetingRetry.maximumAttempts == 6)
        let waits = (1...5).map { attempts -> TimeInterval in
            let next = AfterMeetingRetry.apply(.transient("busy"), to: entry(attempts: attempts), now: t0)
            #expect(next.state == .pending)
            #expect(next.lastError == "busy")
            #expect(next.finishedAt == nil)
            return (next.nextAttemptAt ?? t0).timeIntervalSince(t0)
        }
        #expect(waits == [60, 300, 1_800, 7_200, 21_600])
    }

    @Test func theSixthTransientFailureGivesUp() {
        let last = AfterMeetingRetry.apply(.transient("HTTP 503"), to: entry(attempts: 6), now: t0)
        #expect(last.state == .failed)
        #expect(last.nextAttemptAt == nil)
        #expect(last.finishedAt == t0)
        #expect(last.lastError == "HTTP 503 (gave up after 6 attempts)")
    }

    @Test func aPermanentFailureEndsAtOnce() {
        let failed = AfterMeetingRetry.apply(.permanent("Exit 1: no such host"), to: entry(attempts: 1), now: t0)
        #expect(failed.state == .failed)
        #expect(failed.nextAttemptAt == nil)
        #expect(failed.lastError == "Exit 1: no such host")
    }

    @Test func successClearsTheErrorAndKeepsADetail() {
        var waiting = AfterMeetingRetry.apply(.transient("offline"), to: entry(attempts: 1), now: t0)
        waiting.attempts = 2
        let done = AfterMeetingRetry.apply(.done("HTTP 204"), to: waiting, now: t0.addingTimeInterval(60))
        #expect(done.state == .done)
        #expect(done.lastError == nil)
        #expect(done.nextAttemptAt == nil)
        #expect(done.detail == "HTTP 204")
        #expect(done.finishedAt == t0.addingTimeInterval(60))
    }

    @Test func aSummaryStartsOnlyActionsThatNeverRanHere() {
        var record = AfterMeetingRecord()
        let all = AfterMeetingAction.runOrder
        #expect(AfterMeetingPlan.automatic(enabled: [.command, .notes], record: record) == [.notes, .command])
        record[.notes] = AfterMeetingEntry(state: .failed, trigger: .automatic, attempts: 1, queuedAt: t0)
        record[.webhook] = AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0)
        // A re-summarize starts neither a failed nor a done action again.
        #expect(AfterMeetingPlan.automatic(enabled: all, record: record) == [.reminders, .agent, .prompt, .command])
    }

    @Test func dueListsPendingEnabledActionsSoonestFirst() {
        var record = AfterMeetingRecord()
        record[.command] = AfterMeetingEntry(trigger: .automatic, attempts: 1, queuedAt: t0, nextAttemptAt: t0.addingTimeInterval(300))
        record[.webhook] = AfterMeetingEntry(trigger: .automatic, attempts: 1, queuedAt: t0, nextAttemptAt: t0.addingTimeInterval(60))
        record[.notes] = AfterMeetingEntry(trigger: .automatic, attempts: 0, queuedAt: t0)     // cut short by a quit
        record[.reminders] = AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0)
        let due = AfterMeetingPlan.due(record: record, enabled: AfterMeetingAction.runOrder, now: t0)
        #expect(due.map(\.action) == [.notes, .webhook, .command])
        #expect(due.map(\.at) == [t0, t0.addingTimeInterval(60), t0.addingTimeInterval(300)])
        // An action turned off in Settings waits; it is not run.
        #expect(AfterMeetingPlan.due(record: record, enabled: [.notes], now: t0).map(\.action) == [.notes])
    }

    @Test func aNewRoundKeepsWhatWasMadeBefore() {
        var record = AfterMeetingRecord()
        record[.reminders] = AfterMeetingEntry(
            state: .failed, trigger: .automatic, attempts: 6, queuedAt: t0, lastError: "x",
            reminders: [ReminderLink(itemKey: "k1", reminderId: "r1")])
        record[.notes] = AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0,
                                           noteFile: "2026-01-01 Invented.md", noteHash: "aa")
        let later = t0.addingTimeInterval(3_600)
        let reminders = AfterMeetingPlan.newRound(of: .reminders, in: record, trigger: .byHand, now: later)
        #expect(reminders.state == .pending && reminders.attempts == 0 && reminders.lastError == nil)
        #expect(reminders.trigger == .byHand && reminders.queuedAt == later)
        #expect(reminders.reminders == [ReminderLink(itemKey: "k1", reminderId: "r1")])
        let notes = AfterMeetingPlan.newRound(of: .notes, in: record, trigger: .byHand, now: later)
        #expect(notes.noteFile == "2026-01-01 Invented.md" && notes.noteHash == "aa")
    }
}
