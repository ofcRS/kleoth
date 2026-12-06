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

    /// The event's notes as they are kept: trimmed, nil when blank, at most `notesLimit` characters.
    public static func storedNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.count > notesLimit ? String(trimmed.prefix(notesLimit)) : trimmed
    }

    /// The other people of the meeting, the user out, the organizer added when
    /// the attendee list lacks them, one entry per address (or per name for an
    /// entry without one; the entry with a real name wins). Empty without attendees.
    public var otherPeople: [MeetingAttendee] {
        var out: [MeetingAttendee] = []
        for person in (calendarAttendees ?? []) + (calendarOrganizer.map { [$0] } ?? []) where !person.isUser {
            guard person.displayName != nil else { continue }
            if let index = out.firstIndex(where: { $0.isSamePerson(as: person) }) {
                let named = !(person.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if named, out[index].name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    out[index].name = person.name
                }
                if out[index].email == nil { out[index].email = person.email }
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

    /// The same address; or, when either has none, the same name (case aside).
    public func isSamePerson(as other: MeetingAttendee) -> Bool {
        if let a = email?.lowercased(), let b = other.email?.lowercased() { return a == b }
        guard let a = displayName?.lowercased(), let b = other.displayName?.lowercased() else { return false }
        return a == b
    }
}

/// How a meeting was started (`MeetingContext.startedFrom`). `calendar`: a
/// Record button in the popover's Up next list.
public enum MeetingStartOrigin: String, Sendable {
    case pill, offer, menu, shortcut, calendar
}
