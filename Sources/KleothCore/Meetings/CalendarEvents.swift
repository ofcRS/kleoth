import Foundation

/// The events near a meeting's start, read once. Who asks later, with the call's app or the end known, chooses again from them.
public struct CalendarEvents: Sendable, Equatable {
    public struct Event: Sendable, Equatable {
        public var candidate: CalendarCandidate
        /// Nil without a title.
        public var facts: CalendarEventFacts?

        public init(candidate: CalendarCandidate, facts: CalendarEventFacts?) {
            self.candidate = candidate
            self.facts = facts
        }

        /// An event that isn't the user's keeps no people and no notes.
        var kept: CalendarEventFacts? { candidate.belongsToUser ? facts : facts?.withoutPeopleAndNotes() }
    }

    public var events: [Event]

    public init(_ events: [Event]) { self.events = events }

    /// Where the read ends: past the event the recording was started for, however far ahead it is.
    public static func fetchEnd(at start: Date, pinned: CalendarEventKey?) -> Date {
        max(start.addingTimeInterval(CalendarEventMatcher.window), pinned?.start.addingTimeInterval(60) ?? .distantPast)
    }

    /// The meeting's event, as `meta.json` gets it (`CalendarEventMatcher`).
    public func best(at start: Date, service: String?, pinned: CalendarEventKey?, recordingEnd: Date?) -> CalendarEventFacts? {
        let best = CalendarEventMatcher.best(events.map(\.candidate), at: start, serviceId: service, pinned: pinned, recordingEnd: recordingEnd)
        return best.flatMap { best in events.first { $0.candidate == best }?.kept }
    }

    /// The event the call's page shows: the one its Record was clicked for, however far ahead, else the meeting's.
    public func onPage(at start: Date, service: String?, pinned: CalendarEventKey?, now: Date) -> CalendarEventFacts? {
        let clicked = pinned.flatMap { key in events.first { key.matches($0.candidate) && !$0.candidate.isOutright }?.kept }
        return clicked ?? best(at: start, service: service, pinned: pinned, recordingEnd: now)
    }
}
