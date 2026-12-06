import EventKit
import Foundation
import KleothCore

/// EventKit → the Core matcher (meetings-in-the-pill design §3.2.6;
/// personal-context design §1, §2.1). Every entry checks the authorization
/// status first and returns nil (or nothing) without full access: it never
/// requests access (only a click does — `RecordingController.requestCalendarAccess`)
/// and never creates an `EKEventStore` without it. A demo launch reads no
/// calendar. Nothing here logs: event titles, attendees and notes stay out of
/// the log.
enum CalendarLookup {
    /// The event a meeting belongs to: its title, the other people in it
    /// (`CalendarParticipants.names`), how many they are
    /// (`otherAttendeeCount`: nameless ones too — the one-to-one rule), its
    /// span, and the facts `meta.json` keeps (personal-context design §2.1).
    struct Info: Equatable {
        var title: String
        var participants: [String]
        var otherAttendees: Int
        var start: Date
        var end: Date
        /// The event's notes, as the organizer wrote them (agenda, links).
        /// "Check that" quotes them to the user's own agent (live-check design
        /// §3.3); `stop()` keeps up to 4,000 characters in `meta.json`. Nil when
        /// empty. Never logged.
        var notes: String? = nil
        /// `calendar_event_id`: the external id, else the local one.
        var eventId: String? = nil
        /// `calendar_series_key`: the external id, only for a recurring event.
        var seriesKey: String? = nil
        /// The calendar's title ("Work").
        var calendarName: String? = nil
        /// People only (rooms and resources out), calendar order, at most 100.
        var attendees: [MeetingAttendee] = []
        var organizer: MeetingAttendee? = nil
    }

    /// One row of the popover's Up next.
    struct Upcoming: Equatable, Identifiable {
        var key: CalendarEventKey
        var title: String
        var start: Date
        var end: Date
        var id: String { "\(key.id)@\(key.start.timeIntervalSinceReferenceDate)" }

        /// In progress at `now`.
        func isRunning(at now: Date) -> Bool { start <= now && end > now }
    }

    /// Full access to events already given. A class-level status read: no
    /// store, no prompt. Always false on a demo launch.
    static var isAuthorized: Bool {
        !DemoMode.isOn && EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// The events of `meetingInfo`'s window around `date`, mapped for the
    /// matcher; nil without full access.
    static func candidates(around date: Date) -> [CalendarCandidate]? {
        guard isAuthorized else { return nil }
        return events(around: date, pinned: nil).map(candidate)
    }

    /// The event `CalendarEventMatcher.best` picks for a recording that started
    /// at `date` (`serviceHint`: the detected service, e.g. "Zoom" — a link to
    /// it in the event wins; `pinned`: the event an Up next row started it for,
    /// which wins while it exists), with a non-blank title; nil without full
    /// access or without such an event. Fetches [date − 12 h, date + 5 min]
    /// (to the pinned event's start when later), so an event in progress is
    /// always among the candidates.
    static func meetingInfo(at date: Date, serviceHint: String?, pinned: CalendarEventKey? = nil) -> Info? {
        guard isAuthorized else { return nil }
        let pairs = events(around: date, pinned: pinned).map { (event: $0, candidate: candidate($0)) }
        guard let best = CalendarEventMatcher.best(pairs.map(\.candidate), at: date, serviceId: serviceHint, pinned: pinned),
              let event = pairs.first(where: { $0.candidate == best })?.event,
              let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
        else { return nil }
        let attendees = (event.attendees ?? []).map(attendee)
        let organizer = event.organizer.map(attendee)
        let id = eventId(event)
        return Info(
            title: title,
            participants: CalendarParticipants.names(attendees: attendees, organizer: organizer),
            otherAttendees: CalendarParticipants.otherAttendeeCount(attendees: attendees, organizer: organizer),
            start: event.startDate, end: event.endDate,
            notes: event.notes.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
            eventId: id,
            seriesKey: (event.hasRecurrenceRules || event.isDetached) ? id : nil,
            calendarName: event.calendar?.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            attendees: Array((event.attendees ?? []).filter { !isRoomOrResource($0) }.prefix(MeetingContext.attendeeLimit)
                .map(meetingAttendee)),
            organizer: event.organizer.flatMap { isRoomOrResource($0) ? nil : meetingAttendee($0) }
        )
    }

    /// Today's next events for Up next (`UpcomingEvents.pick`): in progress or
    /// later today, at most 3, meetings first. Empty without full access.
    static func upcoming(from now: Date, limit: Int = 3) -> [Upcoming] {
        guard isAuthorized else { return [] }
        let calendar = Calendar.current
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return [] }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-CalendarEventMatcher.lookBack), end: endOfDay, calendars: nil)
        let events = store.events(matching: predicate)
        let candidates = events.map(candidate)
        return UpcomingEvents.pick(candidates, now: now, until: endOfDay, limit: limit).compactMap { picked in
            guard let key = picked.key else { return nil }
            let title = picked.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return Upcoming(key: key, title: title.isEmpty ? "Untitled event" : title, start: picked.start, end: picked.end)
        }
    }

    // MARK: - EventKit

    private static func events(around date: Date, pinned: CalendarEventKey?) -> [EKEvent] {
        let store = EKEventStore()
        var end = date.addingTimeInterval(CalendarEventMatcher.window)
        if let pinned, pinned.start >= end { end = pinned.start.addingTimeInterval(60) }
        let predicate = store.predicateForEvents(
            withStart: date.addingTimeInterval(-CalendarEventMatcher.lookBack),
            end: end,
            calendars: nil
        )
        return store.events(matching: predicate)
    }

    /// `calendar_event_id`: the server's id (the same on every device and for
    /// every occurrence of a recurring event), else the local one.
    private static func eventId(_ event: EKEvent) -> String? {
        let external = event.calendarItemExternalIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let external, !external.isEmpty { return external }
        let local = event.calendarItemIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? nil : local
    }

    private static func candidate(_ event: EKEvent) -> CalendarCandidate {
        let attendees = event.attendees ?? []
        let others = attendees.filter { !$0.isCurrentUser && !isRoomOrResource($0) }
        let declined = attendees.contains { $0.isCurrentUser && $0.participantStatus == .declined }
        // Where a call link can sit: the URL field, the location, the notes.
        let link = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        return CalendarCandidate(
            title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            isCancelled: event.status == .canceled, declinedByUser: declined,
            otherAttendeeCount: others.count, linkText: link, eventId: eventId(event)
        )
    }

    /// `EKParticipant.url` is the address (`mailto:…`; a `urn:uuid:` for some
    /// accounts) — `CalendarParticipants` strips the scheme and reads no name
    /// from a non-address.
    private static func attendee(_ participant: EKParticipant) -> CalendarParticipants.Attendee {
        CalendarParticipants.Attendee(
            name: participant.name, email: participant.url.absoluteString,
            isUser: participant.isCurrentUser, isRoomOrResource: isRoomOrResource(participant)
        )
    }

    /// The person as `meta.json` keeps them: the address only from a `mailto:` URL.
    private static func meetingAttendee(_ participant: EKParticipant) -> MeetingAttendee {
        MeetingAttendee(
            name: participant.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            email: MeetingAttendee.address(fromURL: participant.url.absoluteString),
            isUser: participant.isCurrentUser,
            status: status(participant.participantStatus)
        )
    }

    private static func status(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        case .pending: "pending"
        case .delegated: "delegated"
        case .completed: "completed"
        case .inProcess: "in_process"
        default: "unknown"
        }
    }

    private static func isRoomOrResource(_ participant: EKParticipant) -> Bool {
        participant.participantType == .room || participant.participantType == .resource
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
