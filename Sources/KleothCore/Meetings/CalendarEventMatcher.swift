import Foundation

/// An EventKit event, EventKit-free (`CalendarLookup` in the app maps it).
public struct CalendarCandidate: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var isCancelled: Bool
    public var declinedByUser: Bool
    /// Excludes the user, rooms and resources.
    public var otherAttendeeCount: Int
    /// URL + location + notes, for the service match.
    public var linkText: String
    /// The event's id (`CalendarLookup`: the server's id, else EventKit's
    /// local one); with `start` it names one occurrence (`key`).
    public var eventId: String?
    /// The user is an attendee or the organizer, or the event sits on a
    /// calendar they can change (`CalendarLookup`; review round item 14). An
    /// event only on a calendar shared with the user (a colleague's) is false:
    /// it loses to any of the user's own, is no Up next row, and its people
    /// and notes are never kept (`CalendarEventFacts.withoutPeopleAndNotes`).
    public var belongsToUser: Bool = true

    public init(title: String, start: Date, end: Date, isAllDay: Bool, isCancelled: Bool, declinedByUser: Bool,
                otherAttendeeCount: Int, linkText: String, eventId: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.isAllDay = isAllDay; self.isCancelled = isCancelled
        self.declinedByUser = declinedByUser; self.otherAttendeeCount = otherAttendeeCount; self.linkText = linkText
        self.eventId = eventId
    }

    /// The occurrence this is: its id and its start. Nil without an id.
    public var key: CalendarEventKey? {
        guard let id = eventId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return CalendarEventKey(id: id, start: start)
    }

    /// Out of every choice whatever the time: all-day, cancelled, declined,
    /// or a timed event longer than `CalendarEventMatcher.maximumSpan` (a
    /// week-long "conference" block is no call).
    var isOutright: Bool {
        isAllDay || isCancelled || declinedByUser || end.timeIntervalSince(start) > CalendarEventMatcher.maximumSpan
    }

    /// Other people, or a link to a call in its URL, location or notes.
    public var looksLikeAMeeting: Bool {
        otherAttendeeCount > 0 || MeetingServiceMatcher.hasCallLink(linkText)
    }
}

/// One occurrence of a calendar event: the id every occurrence of a series
/// shares, and this occurrence's start. "Up next" pins a recording to one.
public struct CalendarEventKey: Sendable, Equatable, Hashable {
    public var id: String
    public var start: Date
    public init(id: String, start: Date) { self.id = id; self.start = start }

    /// The same occurrence: the same id, and starts within a second (EventKit
    /// dates round-trip through ISO strings and `Date` arithmetic).
    public func matches(_ candidate: CalendarCandidate) -> Bool {
        guard let key = candidate.key else { return false }
        return key.id == id && abs(key.start.timeIntervalSince(start)) < 1
    }
}

/// Next in the menu bar window (personal-context design §1): the user's own
/// events still to come today — running now or starting before `until` —
/// with all-day, cancelled, declined and overlong ones out, and one row per
/// occurrence (the same invite on two accounts: one key, review round item 13).
/// Those with other people or a call link come first, then the rest; each
/// group by start. All of them: the window counts what it doesn't list (`MenuNext`).
public enum UpcomingEvents {
    public static func pick(_ candidates: [CalendarCandidate], now: Date, until: Date) -> [CalendarCandidate] {
        var seen = Set<CalendarEventKey>()
        let open = candidates.filter { !$0.isOutright && $0.belongsToUser && $0.end > now && $0.start < until }
            .filter { candidate in candidate.key.map { seen.insert($0).inserted } ?? true }
        let meetings = open.filter(\.looksLikeAMeeting).sorted(by: earlier)
        let rest = open.filter { !$0.looksLikeAMeeting }.sorted(by: earlier)
        return meetings + rest
    }

    private static func earlier(_ a: CalendarCandidate, _ b: CalendarCandidate) -> Bool {
        a.start != b.start ? a.start < b.start : a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

/// Which calendar event a recording belongs to (design §3.2.6): among the
/// events overlapping ±5 min of the start — so one already running when the
/// recording starts too, however long ago it began — with all-day,
/// cancelled, declined and overlong ones out, one whose URL/location/notes
/// name the detected service beats one with other attendees, which beats a
/// solo block; then the closest start; then the shorter event. The user's own
/// events (`CalendarCandidate.belongsToUser`) beat all of those on a calendar
/// shared with them. A pinned occurrence ("Up next" started the recording for
/// it) beats them all while it is near the recording (`pinHolds`: it overlaps
/// the recording or starts within `pinLead` of its start — review round item
/// 4; a misclick hours away pins nothing).
public enum CalendarEventMatcher {
    public static let window: TimeInterval = 300
    /// A pinned event may start at most this long after the recording did.
    public static let pinLead: TimeInterval = 900
    /// A timed event longer than this is out, like an all-day one.
    public static let maximumSpan: TimeInterval = 12 * 3600
    /// How far before a recording's start the app asks EventKit for events,
    /// so one that began long ago and still runs is fetched whatever
    /// EventKit's overlap rule is (longer ones are out anyway).
    public static let lookBack: TimeInterval = maximumSpan

    /// The latest start a pin may have: `pinLead` after the recording's
    /// start, or its end (`recordingEnd`; now for a running one) when later.
    static func latestPinnedStart(at start: Date, recordingEnd: Date?) -> Date {
        max(start.addingTimeInterval(pinLead), recordingEnd ?? start)
    }

    /// The pinned event still counts: it ends after the recording started and
    /// starts no later than `latestPinnedStart`.
    public static func pinHolds(_ event: CalendarCandidate, at start: Date, recordingEnd: Date?) -> Bool {
        event.end > start && event.start <= latestPinnedStart(at: start, recordingEnd: recordingEnd)
    }

    /// Where the app's EventKit query for `best` ends: `window` after the
    /// start, or — for a pin that could still hold — just past the pinned
    /// start. A pin far off widens nothing.
    public static func fetchEnd(at start: Date, pinned: CalendarEventKey?, recordingEnd: Date?) -> Date {
        let end = start.addingTimeInterval(window)
        guard let pinned, pinned.start >= end,
              pinned.start <= latestPinnedStart(at: start, recordingEnd: recordingEnd) else { return end }
        return pinned.start.addingTimeInterval(60)
    }

    /// `serviceId` is the detected service as an id ("google-meet") or as the
    /// name the detector reports ("Google Meet"); nil or blank → no service tier.
    /// `recordingEnd`: when the recording stopped (now while it runs; nil = its start).
    public static func best(_ candidates: [CalendarCandidate], at start: Date, serviceId: String?,
                            pinned: CalendarEventKey? = nil, recordingEnd: Date? = nil) -> CalendarCandidate? {
        if let pinned, let event = candidates.first(where: {
            pinned.matches($0) && !$0.isOutright && pinHolds($0, at: start, recordingEnd: recordingEnd)
        }) {
            return event
        }
        let service = serviceId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = service.flatMap { $0.isEmpty ? nil : MeetingServiceMatcher.linkTokens(forService: $0) } ?? []
        func tier(_ c: CalendarCandidate) -> Int {
            let link = c.linkText.lowercased()
            if !tokens.isEmpty, tokens.contains(where: { link.contains($0) }) { return 0 }
            return c.otherAttendeeCount > 0 ? 1 : 2
        }
        return candidates
            .filter { !$0.isOutright }
            .filter { $0.start <= start.addingTimeInterval(window) && $0.end >= start.addingTimeInterval(-window) }
            .min { a, b in
                if a.belongsToUser != b.belongsToUser { return a.belongsToUser }
                let ta = tier(a), tb = tier(b)
                if ta != tb { return ta < tb }
                let da = abs(a.start.timeIntervalSince(start)), db = abs(b.start.timeIntervalSince(start))
                if da != db { return da < db }
                return a.end.timeIntervalSince(a.start) < b.end.timeIntervalSince(b.start)
            }
    }
}

public enum CalendarParticipants {
    public struct Attendee: Sendable, Equatable {
        public var name: String?
        public var email: String?
        public var isUser: Bool
        public var isRoomOrResource: Bool
        public init(name: String?, email: String?, isUser: Bool, isRoomOrResource: Bool) {
            self.name = name; self.email = email; self.isUser = isUser; self.isRoomOrResource = isRoomOrResource
        }
    }

    /// Display names: the user and rooms dropped, the organizer added when
    /// missing, one entry per person, calendar order kept. The same person =
    /// the same address, or — when one side has no address — the same name;
    /// the entry with a real name wins (a one-to-one call counts one other
    /// person, Q6). Two people who share a name stay two.
    public static func names(attendees: [Attendee], organizer: Attendee?) -> [String] {
        var out: [(name: String, address: String?, named: Bool)] = []
        let all = attendees + (organizer.map { [$0] } ?? [])
        for attendee in all where !attendee.isUser && !attendee.isRoomOrResource {
            guard let name = displayName(name: attendee.name, email: attendee.email) else { continue }
            let address = normalizedAddress(attendee.email)
            let named = !(attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let same = out.firstIndex { entry in
                if let address, let other = entry.address { return address == other }
                return entry.name.lowercased() == name.lowercased()
            }
            guard let index = same else {
                out.append((name, address, named))
                continue
            }
            if named, !out[index].named { out[index].name = name; out[index].named = true }
            if out[index].address == nil { out[index].address = address }
        }
        return out.map(\.name)
    }

    /// How many other people the event has, for the one-to-one rule (Q6):
    /// everyone `names` counts, plus each attendee it can't name who still
    /// has an identity — another URL (a `urn:uuid:`, a principal path),
    /// counted once per URL. The user and rooms never count. A nameless
    /// attendee may be someone `names` already has: counting them again only
    /// costs a "Them" where a name would do, never a wrong name.
    public static func otherAttendeeCount(attendees: [Attendee], organizer: Attendee?) -> Int {
        let all = attendees + (organizer.map { [$0] } ?? [])
        var unnamed = Set<String>()
        for attendee in all where !attendee.isUser && !attendee.isRoomOrResource
            && displayName(name: attendee.name, email: attendee.email) == nil {
            guard let url = attendee.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !url.isEmpty else { continue }
            unnamed.insert(url)
        }
        return names(attendees: attendees, organizer: organizer).count + unnamed.count
    }

    /// A name, else the address's local part made readable when it has a
    /// separator ("anna.petrova+cal@acme.com" → "Anna Petrova"), else the
    /// address. Nil without an address: a `urn:uuid:` or a principal path is
    /// no name.
    public static func displayName(name: String?, email: String?) -> String? {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        guard var address = email?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return nil }
        if address.lowercased().hasPrefix("mailto:") { address = String(address.dropFirst(7)) }
        guard let at = address.firstIndex(of: "@"), at != address.startIndex else { return nil }
        var local = address[..<at]
        if let plus = local.firstIndex(of: "+") { local = local[..<plus] }   // a +tag is no part of the name
        let parts = local.split(whereSeparator: { $0 == "." || $0 == "_" || $0 == "-" }).filter { !$0.isEmpty }
        guard parts.count >= 2 else { return address }
        return parts.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }

    /// The address that identifies a person: `mailto:` stripped, trimmed,
    /// lowercased; nil when it is not an address.
    static func normalizedAddress(_ email: String?) -> String? {
        guard var address = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        if address.hasPrefix("mailto:") { address = String(address.dropFirst(7)) }
        guard let at = address.firstIndex(of: "@"), at != address.startIndex else { return nil }
        return address
    }
}
