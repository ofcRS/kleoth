import Foundation

/// The calendar event a meeting belongs to, as the app's `CalendarLookup`
/// reads it from EventKit (meetings-in-the-pill design §3.2.6;
/// personal-context design §1, §2.1): its title, the other people in it
/// (`CalendarParticipants.names`), how many they are (`otherAttendeeCount`:
/// nameless ones too — the one-to-one rule), its span, and the facts
/// `meta.json` keeps. Never logged.
public struct CalendarEventFacts: Sendable, Equatable {
    public var title: String
    public var participants: [String]
    public var start: Date
    public var end: Date
    public var otherAttendees: Int
    /// `calendar_event_id`: the external id, else the local one.
    public var eventId: String?
    /// `calendar_series_key`: the external id, only for a recurring event.
    public var seriesKey: String?
    /// The calendar's title ("Work").
    public var calendarName: String?
    /// People only (rooms and resources out), calendar order, at most
    /// `MeetingContext.attendeeLimit`.
    public var attendees: [MeetingAttendee]
    public var organizer: MeetingAttendee?
    /// The event's notes, as the organizer wrote them (agenda, links).
    /// "Check that" quotes them to the user's own agent (live-check design
    /// §3.3); `stop()` keeps up to 4,000 characters in `meta.json`. Nil when empty.
    public var notes: String?

    public init(title: String, participants: [String] = [], start: Date, end: Date, otherAttendees: Int = 0,
                eventId: String? = nil, seriesKey: String? = nil, calendarName: String? = nil,
                attendees: [MeetingAttendee] = [], organizer: MeetingAttendee? = nil, notes: String? = nil) {
        self.title = title; self.participants = participants; self.start = start; self.end = end
        self.otherAttendees = otherAttendees; self.eventId = eventId; self.seriesKey = seriesKey
        self.calendarName = calendarName; self.attendees = attendees; self.organizer = organizer; self.notes = notes
    }

    /// The facts of an event that is not the user's (only on a calendar shared
    /// with them, `CalendarCandidate.belongsToUser` false; review round item
    /// 14): its title, span, ids and head count stay; its people, the names
    /// read from them and its notes are never kept, so nothing stores or sends them.
    public func withoutPeopleAndNotes() -> CalendarEventFacts {
        var facts = self
        facts.participants = []
        facts.attendees = []
        facts.organizer = nil
        facts.notes = nil
        return facts
    }
}
