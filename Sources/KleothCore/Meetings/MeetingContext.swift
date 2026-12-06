import Foundation

/// Where a meeting happened (design §3.2.6, §4.5) — stored in `meta.json` as
/// `context`, every key optional, snake_case through `MeetingStore`'s
/// strategies (acronym-free names, so each round-trips). Written once, at
/// stop, and carried whole by every later writer.
public struct MeetingContext: Codable, Sendable, Equatable {
    /// `MeetingStartOrigin` raw value.
    public var startedFrom: String?
    public var appName: String?
    public var appBundleId: String?
    /// "Zoom", "Google Meet", "Slack" — the detector's service name.
    public var service: String?
    /// Only a window title that matched a meeting pattern (capped).
    public var windowTitle: String?
    public var calendarTitle: String?
    /// ISO 8601.
    public var calendarStart: String?
    public var calendarEnd: String?
    /// The event's other people (`CalendarParticipants.otherAttendeeCount`:
    /// the user and rooms out, a nameless attendee in) — whether the meeting
    /// is one-to-one (Q6). Nil without an event, and in a meeting from before it.
    public var calendarOtherAttendees: Int?
    /// How long the app held the mic during the recording.
    public var micSeconds: Double?

    // The event's facts (personal-context design §2.1). Every one nil without
    // an event, and in a meeting recorded before 2026-12-06.

    /// The event's id: the server's (`calendarItemExternalIdentifier`, the
    /// same on every device and for every occurrence of a series), else
    /// EventKit's local one. With `calendarStart` it names one occurrence.
    public var calendarEventId: String?
    /// The same id, kept only when the event recurs: meetings of one series share it.
    public var calendarSeriesKey: String?
    /// The calendar the event is in ("Work").
    public var calendarName: String?
    /// The event's people (rooms and resources out), calendar order, at most
    /// `attendeeLimit`.
    public var calendarAttendees: [MeetingAttendee]?
    public var calendarOrganizer: MeetingAttendee?
    /// The event's notes (its agenda), at most `notesLimit` characters.
    public var calendarNotes: String?

    /// At most this many attendees are kept.
    public static let attendeeLimit = 100
    /// At most this many characters of the event's notes are kept.
    public static let notesLimit = 4_000

    public init(startedFrom: String? = nil, appName: String? = nil, appBundleId: String? = nil, service: String? = nil,
                windowTitle: String? = nil, calendarTitle: String? = nil, calendarStart: String? = nil,
                calendarEnd: String? = nil, calendarOtherAttendees: Int? = nil, micSeconds: Double? = nil,
                calendarEventId: String? = nil, calendarSeriesKey: String? = nil, calendarName: String? = nil,
                calendarAttendees: [MeetingAttendee]? = nil, calendarOrganizer: MeetingAttendee? = nil,
                calendarNotes: String? = nil) {
        self.startedFrom = startedFrom; self.appName = appName; self.appBundleId = appBundleId; self.service = service
        self.windowTitle = windowTitle; self.calendarTitle = calendarTitle; self.calendarStart = calendarStart
        self.calendarEnd = calendarEnd; self.calendarOtherAttendees = calendarOtherAttendees; self.micSeconds = micSeconds
        self.calendarEventId = calendarEventId; self.calendarSeriesKey = calendarSeriesKey; self.calendarName = calendarName
        self.calendarAttendees = calendarAttendees; self.calendarOrganizer = calendarOrganizer; self.calendarNotes = calendarNotes
    }

    /// Any calendar field set: the meeting already names an event (or named
    /// one before it was edited), so nothing recovers over it.
    public var hasCalendarFields: Bool {
        calendarTitle != nil || calendarStart != nil || calendarEnd != nil || calendarOtherAttendees != nil
            || calendarEventId != nil || calendarSeriesKey != nil || calendarName != nil || calendarAttendees != nil
            || calendarOrganizer != nil || calendarNotes != nil
    }

    /// The event's facts in the calendar fields (`stop()`'s lookup, and an old
    /// meeting's recovered one): every one replaced, notes capped
    /// (`storedNotes`), an empty attendee list stored as none.
    public mutating func fill(from facts: CalendarEventFacts) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        calendarTitle = facts.title
        calendarStart = formatter.string(from: facts.start)
        calendarEnd = formatter.string(from: facts.end)
        calendarOtherAttendees = facts.otherAttendees
        calendarEventId = facts.eventId
        calendarSeriesKey = facts.seriesKey
        calendarName = facts.calendarName
        calendarAttendees = facts.attendees.isEmpty ? nil : facts.attendees
        calendarOrganizer = facts.organizer
        calendarNotes = Self.storedNotes(facts.notes)
    }

    /// An old meeting's context after a recovered calendar lookup
    /// (`RecordingController.recoveredCalendarNaming`, review round item 6):
    /// filled from `facts` when it has no calendar field yet (a meeting with
    /// no context gets one); unchanged otherwise, and without facts.
    public static func recovered(_ context: MeetingContext?, facts: CalendarEventFacts?) -> MeetingContext? {
        guard let facts, !(context?.hasCalendarFields ?? false) else { return context }
        var filled = context ?? MeetingContext()
        filled.fill(from: facts)
        return filled
    }

    /// The event's notes as they are kept: trimmed, nil when blank, at most `notesLimit` characters.
    public static func storedNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.count > notesLimit ? String(trimmed.prefix(notesLimit)) : trimmed
    }

    /// Everyone the event lists besides the user, declined or not: whether the
    /// calendar named the meeting's people at all.
    var listsOtherPeople: Bool {
        ((calendarAttendees ?? []) + (calendarOrganizer.map { [$0] } ?? [])).contains { !$0.isUser }
    }

    /// The other people of the meeting: the user and everyone who declined
    /// out, the organizer added when the attendee list lacks them, one entry
    /// per person (`MeetingAttendee.isSamePerson`; the entry with a real name
    /// wins). Empty without attendees.
    public var otherPeople: [MeetingAttendee] {
        var out: [MeetingAttendee] = []
        for person in (calendarAttendees ?? []) + (calendarOrganizer.map { [$0] } ?? [])
        where !person.isUser && !person.declined {
            guard person.displayName != nil else { continue }
            if let index = out.firstIndex(where: { $0.isSamePerson(as: person) }) {
                let named = !(person.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if named, out[index].name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    out[index].name = person.name
                }
                continue
            }
            out.append(person)
        }
        return out
    }
}

/// One person of a calendar event, as `meta.json` keeps it
/// (`calendar_attendees`, `calendar_organizer`).
public struct MeetingAttendee: Codable, Sendable, Equatable {
    public var name: String?
    /// From a `mailto:` participant URL, lowercased; nil for any other URL.
    public var email: String?
    public var isUser: Bool
    /// The response: `accepted`, `declined`, `tentative`, `pending`,
    /// `delegated`, `completed`, `in_process` or `unknown`.
    public var status: String?

    public init(name: String?, email: String?, isUser: Bool = false, status: String? = nil) {
        self.name = name; self.email = email; self.isUser = isUser; self.status = status
    }

    /// The address a participant URL holds ("mailto:Anna@Example.com" →
    /// "anna@example.com"); nil when it is not one (`urn:uuid:`, a principal path).
    public static func address(fromURL url: String?) -> String? {
        CalendarParticipants.normalizedAddress(url)
    }

    /// A name, else one read from the address (`CalendarParticipants.displayName`).
    public var displayName: String? {
        CalendarParticipants.displayName(name: name, email: email)
    }

    /// Declined the invite: not one of the meeting's people.
    public var declined: Bool { status == "declined" }

    /// Who this person is to personal context: `email:` + the address when
    /// they have one, else `name:` + the name (case aside); nil with neither.
    /// One key per person, so the same-person rule is an equivalence (review
    /// round item 1): an address never matches a bare name, and two
    /// addresses never match through a shared name.
    public var identityKey: String? {
        if let address = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !address.isEmpty {
            return "email:" + address
        }
        guard let name = displayName?.lowercased() else { return nil }
        return "name:" + name
    }

    /// The same address when both have one; the same name (case aside) when
    /// neither has; never one with an address and one without.
    public func isSamePerson(as other: MeetingAttendee) -> Bool {
        guard let key = identityKey else { return false }
        return key == other.identityKey
    }
}

/// How a meeting was started (`MeetingContext.startedFrom`). `calendar`: a
/// Record button in the popover's Up next list.
public enum MeetingStartOrigin: String, Sendable {
    case pill, offer, menu, shortcut, calendar
}
