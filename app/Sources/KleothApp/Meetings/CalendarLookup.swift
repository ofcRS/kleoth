import EventKit
import Foundation
import KleothCore

/// EventKit → the Core matcher (meetings-in-the-pill design §3.2.6;
/// personal-context design §1, §2.1, §11). Every entry checks the
/// authorization status first and returns nil (or nothing) without full
/// access: it never requests access (only a click does —
/// `RecordingController.requestCalendarAccess`) and never makes an
/// `EKEventStore` without it. Every read goes through `CalendarStore`: one
/// store for the app's life, read on its own queue, never the main thread
/// (review round item 12). A demo launch reads no calendar. Nothing here
/// logs: event titles, attendees and notes stay out of the log.
enum CalendarLookup {
    /// The event a meeting belongs to (`CalendarEventFacts`).
    typealias Info = CalendarEventFacts

    /// One row of the menu bar window's Next.
    struct Upcoming: Equatable, Identifiable, Sendable {
        var key: CalendarEventKey
        var title: String
        var start: Date
        var end: Date
        /// The other people's names.
        var people: [String] = []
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
    /// matcher; nil without full access. Synchronous, for a call offer's
    /// text (`MeetingDetectionController`, cached there per source): the one
    /// store, on its queue, with the caller waiting.
    static func candidatesNow(around date: Date) -> [CalendarCandidate]? {
        CalendarStore.shared.readNow { store in
            events(in: store, from: date, to: date.addingTimeInterval(CalendarEventMatcher.window)).map(candidate)
        }
    }

    /// The events near a recording's start, from 12 h before it, so one in
    /// progress is always among them, to `CalendarEvents.fetchEnd`; nil
    /// without full access.
    static func events(near start: Date, pinned: CalendarEventKey?) async -> CalendarEvents? {
        await CalendarStore.shared.read { store in
            CalendarEvents(events(in: store, from: start, to: CalendarEvents.fetchEnd(at: start, pinned: pinned))
                .map { .init(candidate: candidate($0), facts: info($0)) })
        }
    }

    /// The event `CalendarEventMatcher.best` picks for a recording that ran
    /// from `date` to `recordingEnd` (nil: only its start is known;
    /// `serviceHint`: the detected service, e.g. "Zoom", whose link in the
    /// event wins; `pinned`: the event an Up next row started it for, which
    /// wins while it is near the recording); nil without full access or
    /// without such an event.
    static func meetingInfo(at date: Date, serviceHint: String?, pinned: CalendarEventKey? = nil,
                            recordingEnd: Date? = nil) async -> Info? {
        await events(near: date, pinned: pinned)?.best(at: date, service: serviceHint, pinned: pinned, recordingEnd: recordingEnd)
    }

    /// Today's next events for Up next (`UpcomingEvents.pick`): the user's
    /// own, in progress or later today, one row per occurrence, at most 3,
    /// meetings first. Empty without full access.
    static func upcoming(from now: Date, limit: Int = 3) async -> [Upcoming] {
        let calendar = Calendar.current
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return [] }
        let rows: [Upcoming]? = await CalendarStore.shared.read { store in
            let pairs = events(in: store, from: now, to: endOfDay).map { (event: $0, candidate: candidate($0)) }
            return UpcomingEvents.pick(pairs.map(\.candidate), now: now, until: endOfDay, limit: limit).compactMap { picked in
                guard let key = picked.key else { return nil }
                let title = picked.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let people = pairs.first { $0.candidate == picked }.flatMap { info($0.event)?.participants } ?? []
                return Upcoming(key: key, title: title.isEmpty ? "Untitled event" : title, start: picked.start, end: picked.end, people: people)
            }
        }
        return rows ?? []
    }

    // MARK: - EventKit (on `CalendarStore`'s queue only)

    /// Every calendar's events from `lookBack` before `start` to `end`. Which
    /// of them are the user's is each candidate's `belongsToUser`.
    private static func events(in store: EKEventStore, from start: Date, to end: Date) -> [EKEvent] {
        let predicate = store.predicateForEvents(
            withStart: start.addingTimeInterval(-CalendarEventMatcher.lookBack), end: end, calendars: nil)
        return store.events(matching: predicate)
    }

    /// The facts `meta.json` keeps; nil for a blank title.
    private static func info(_ event: EKEvent) -> Info? {
        guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let attendees = (event.attendees ?? []).map(attendee)
        let organizer = event.organizer.map(attendee)
        let id = eventId(event)
        return Info(
            title: title,
            participants: CalendarParticipants.names(attendees: attendees, organizer: organizer),
            start: event.startDate, end: event.endDate,
            otherAttendees: CalendarParticipants.otherAttendeeCount(attendees: attendees, organizer: organizer),
            eventId: id,
            seriesKey: (event.hasRecurrenceRules || event.isDetached) ? id : nil,
            calendarName: event.calendar?.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            attendees: Array((event.attendees ?? []).filter { !isRoomOrResource($0) }.prefix(MeetingContext.attendeeLimit)
                .map(meetingAttendee)),
            organizer: event.organizer.flatMap { isRoomOrResource($0) ? nil : meetingAttendee($0) },
            notes: event.notes.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        )
    }

    /// `calendar_event_id`: the server's id (the same on every device and for
    /// every occurrence of a recurring event), else the local one.
    private static func eventId(_ event: EKEvent) -> String? {
        let external = event.calendarItemExternalIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let external, !external.isEmpty { return external }
        let local = event.calendarItemIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? nil : local
    }

    /// The user's event (review round item 14): they are an attendee or the
    /// organizer, or it sits on a calendar they can change. An event only on
    /// a calendar shared with them (a colleague's, read-only) is not.
    private static func belongsToUser(_ event: EKEvent) -> Bool {
        if (event.attendees ?? []).contains(where: \.isCurrentUser) { return true }
        if event.organizer?.isCurrentUser == true { return true }
        return event.calendar?.allowsContentModifications ?? false
    }

    private static func candidate(_ event: EKEvent) -> CalendarCandidate {
        let attendees = event.attendees ?? []
        let others = attendees.filter { !$0.isCurrentUser && !isRoomOrResource($0) }
        let declined = attendees.contains { $0.isCurrentUser && $0.participantStatus == .declined }
        // Where a call link can sit: the URL field, the location, the notes.
        let link = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        var candidate = CalendarCandidate(
            title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            isCancelled: event.status == .canceled, declinedByUser: declined,
            otherAttendeeCount: others.count, linkText: link, eventId: eventId(event)
        )
        candidate.belongsToUser = belongsToUser(event)
        return candidate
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

/// The app's one `EKEventStore` (Apple: a store is costly to make and
/// release — keep one), made at the first read with full access and dropped
/// at the first read without it, so access given again starts a fresh one.
/// Every use of it runs on one serial queue: `read` never on the caller's
/// thread (the main actor waits without blocking), `readNow` with the caller
/// waiting (a call offer's text only).
final class CalendarStore: @unchecked Sendable {
    static let shared = CalendarStore()

    private let queue = DispatchQueue(label: "dev.kleoth.calendar", qos: .userInitiated)
    /// Touched on `queue` only.
    private var store: EKEventStore?

    private init() {}

    /// `body` with the store, on the queue; nil without full access.
    func read<T: Sendable>(_ body: @escaping @Sendable (EKEventStore) -> T) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.withStore(body)) }
        }
    }

    /// `body` with the store, on the queue, the caller waiting; nil without full access.
    func readNow<T>(_ body: (EKEventStore) -> T) -> T? {
        queue.sync { withStore(body) }
    }

    private func withStore<T>(_ body: (EKEventStore) -> T) -> T? {
        guard CalendarLookup.isAuthorized else {
            store = nil
            return nil
        }
        let current = store ?? EKEventStore()
        store = current
        return body(current)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
