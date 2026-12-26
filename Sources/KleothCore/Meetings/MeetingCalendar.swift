import Foundation

/// One calendar read for a running meeting: the first who asks starts it, everyone else gets the same answer. No EventKit here.
@MainActor public final class MeetingCalendar {
    private struct Asked {
        var folder: String
        var number: Int
        var task: Task<CalendarEvents?, Never>
        var answer: CalendarEvents?
    }

    private var asked: Asked?
    private var number = 0

    public init() {}

    /// `read`: nil without access; then the next one asks again.
    public func events(for folder: String, read: @escaping @Sendable () async -> CalendarEvents?) async -> CalendarEvents? {
        if let asked, asked.folder == folder { return await asked.task.value }
        number += 1
        let mine = number, task = Task { await read() }
        asked = Asked(folder: folder, number: mine, task: task, answer: nil)
        let answer = await task.value
        // The meeting can have ended meanwhile, and another one started.
        if asked?.number == mine {
            if answer == nil { asked = nil } else { asked?.answer = answer }
        }
        return answer
    }

    /// The answer, if there is one by now. Never waits.
    public func finished(_ folder: String) -> CalendarEvents? { asked?.folder == folder ? asked?.answer : nil }

    public func ended(_ folder: String) {
        if asked?.folder == folder { asked = nil }
    }

    /// How long Stop waits for the calendar.
    public nonisolated static let longest: TimeInterval = 3

    /// The event a stopped meeting is named from: `pick` in the answer from during the call, else in one read that Stop doesn't wait for
    /// longer than this (the event can have been added meanwhile). A read that hangs keeps the calendar's queue, so the next one hangs
    /// too: only a deadline ends the wait.
    public nonisolated static func atStop(
        _ finished: CalendarEvents?, seconds: TimeInterval = longest, read: @escaping @Sendable () async -> CalendarEvents?,
        pick: @Sendable (CalendarEvents) -> CalendarEventFacts?
    ) async -> CalendarEventFacts? {
        if let found = finished.flatMap(pick) { return found }
        return ((try? await withDeadline(seconds: seconds, operation: read)) ?? nil).flatMap(pick)
    }
}
