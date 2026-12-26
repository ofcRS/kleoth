import Foundation

/// Which of today's next events the menu bar window shows: one, and on a click as many as fit.
public struct MenuNext<Event: Sendable>: Sendable {
    public static var longest: Int { 3 }
    public var shown: [Event]
    /// How many of today's aren't shown.
    public var hidden: Int
    public var canShowLess: Bool { shown.count > 1 }

    /// One that has ended while the window is open is out.
    public init(_ events: [Event], showsAll: Bool, now: Date, end: (Event) -> Date) {
        let open = events.filter { end($0) > now }
        shown = Array(open.prefix(showsAll ? Self.longest : 1))
        hidden = open.count - shown.count
    }
}
