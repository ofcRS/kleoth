import Foundation

/// The ticks a page shows, while clicks, writes and reads overtake each other:
/// a click shows at once, and what the file said before the last click counts
/// no more.
public struct MeetingTicksState: Sendable, Equatable {
    public private(set) var ticks: MeetingTicks
    /// Why a tick wasn't saved; the next click clears it.
    public private(set) var problem: String?
    /// How many clicks there were: a read notes it when it begins.
    public private(set) var now = 0

    public init(_ ticks: MeetingTicks) { self.ticks = ticks }

    /// The click's number, for `saved`; nil when the ticks can't be read.
    public mutating func click(_ done: Bool, _ item: ActionItem) -> Int? {
        guard case .done(var keys) = ticks else { return nil }
        let key = AfterMeetingReminders.itemKey(item)
        if done { keys.insert(key) } else { keys.remove(key) }
        ticks = .done(keys)
        problem = nil
        now += 1
        return now
    }

    /// A read's result. Dropped if there was a click since: its own write
    /// brings what the file says after it.
    public mutating func apply(_ ticks: MeetingTicks, asOf read: Int) {
        if read == now { self.ticks = ticks }
    }

    /// The click was written, or not: `ticks` is what the file says after it.
    public mutating func saved(_ ticks: MeetingTicks, click: Int, problem: String?) {
        apply(ticks, asOf: click)
        if let problem { self.problem = problem }
    }
}
