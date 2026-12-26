import Foundation

/// Which of today's next events the menu bar window shows: one, and the rest on a click.
public struct MenuNext<Event: Sendable>: Sendable {
    public var shown: [Event]
    /// How many more there are. Under Show Less too.
    public var more: Int

    /// One that has ended while the window is open is out.
    public init(_ events: [Event], showsAll: Bool, now: Date, end: (Event) -> Date) {
        let open = events.filter { end($0) > now }
        shown = showsAll ? open : Array(open.prefix(1))
        more = max(0, open.count - 1)
    }
}
