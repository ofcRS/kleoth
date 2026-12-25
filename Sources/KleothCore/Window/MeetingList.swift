import Foundation

/// A meeting as the window's list knows it.
public struct ListedMeeting: Sendable, Equatable, Identifiable {
    public var id: String
    /// The folder's name: what the full-text search answers with.
    public var folder: String
    public var title: String
    public var started: Date?
    /// `meta.json`'s date, for a meeting without a start.
    public var day: String
    public var isTranscribed: Bool
    /// Queued or being worked on.
    public var isWorking: Bool
    /// Nil until it was read.
    public var facts: MeetingListFact?

    public init(id: String, folder: String, title: String, started: Date?, day: String, isTranscribed: Bool, isWorking: Bool, facts: MeetingListFact?) {
        self.id = id
        self.folder = folder
        self.title = title
        self.started = started
        self.day = day
        self.isTranscribed = isTranscribed
        self.isWorking = isWorking
        self.facts = facts
    }
}

/// What the window's list holds. Every list is newest first.
public enum MeetingList {
    public struct Day: Sendable, Equatable, Identifiable {
        public var id: String
        /// "Today", "Friday 18 December".
        public var title: String
        public var meetings: [ListedMeeting]
    }

    public struct Repeating: Sendable, Equatable, Identifiable {
        /// `calendar_series_key`.
        public var id: String
        public var title: String
        public var count: Int
    }

    /// How far back the filter for your tasks looks.
    public static let daysForYou = 30

    public static func shown(_ all: [ListedMeeting], in section: WindowSection, onlyForYou: Bool, now: Date = Date(),
                             calendar: Calendar = .current) -> [ListedMeeting] {
        var meetings: [ListedMeeting]
        switch section {
        case .meetings: meetings = all
        case .notTranscribed: meetings = all.filter { !$0.isTranscribed }
        case .repeating(let key): meetings = all.filter { $0.facts?.seriesKey == key }
        case .dictations, .screenRecordings: return []
        }
        if onlyForYou {
            let first = calendar.date(byAdding: .day, value: -daysForYou, to: calendar.startOfDay(for: now)) ?? .distantPast
            meetings = meetings.filter { ($0.facts?.openTasksForYou ?? 0) > 0 && (date(of: $0, calendar) ?? .distantPast) >= first }
        }
        return meetings
    }

    /// Those whose title or day holds the text, and those the full-text search found (`found`: folder names).
    public static func matching(_ meetings: [ListedMeeting], _ text: String, found: Set<String>) -> [ListedMeeting] {
        guard text.contains(where: { !$0.isWhitespace }) else { return meetings }
        let text = text.lowercased()
        return meetings.filter { $0.title.lowercased().contains(text) || $0.day.contains(text) || found.contains($0.folder) }
    }

    /// What Transcribe All runs on, of those shown.
    public static func toTranscribe(_ shown: [ListedMeeting]) -> [String] {
        shown.filter { !$0.isTranscribed && !$0.isWorking }.map(\.id)
    }

    /// At least three of one series, the five with the latest meeting, named as that one. `open` stays when five others
    /// are newer.
    public static func repeating(_ all: [ListedMeeting], open: String? = nil) -> [Repeating] {
        var groups: [Repeating] = [], places: [String: Int] = [:]
        for meeting in all {
            guard let key = meeting.facts?.seriesKey, !key.isEmpty else { continue }
            if let place = places[key] {
                groups[place].count += 1
            } else {
                places[key] = groups.count
                groups.append(Repeating(id: key, title: meeting.title, count: 1))
            }
        }
        let repeating = groups.filter { $0.count >= 3 }
        return repeating.prefix(5) + repeating.dropFirst(5).filter { $0.id == open }
    }

    public static func dayTitle(_ date: Date) -> String { DayTitle(now: Date(), calendar: .current, locale: .current).text(date) }

    public static func days(_ meetings: [ListedMeeting], now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> [Day] {
        var days: [Day] = [], places: [String: Int] = [:]
        let title = DayTitle(now: now, calendar: calendar, locale: locale)
        for meeting in meetings {
            let day = date(of: meeting, calendar).map(calendar.startOfDay(for:))
            let id = day.map { String(Int($0.timeIntervalSince1970)) } ?? meeting.day
            if let place = places[id] {
                days[place].meetings.append(meeting)
            } else {
                places[id] = days.count
                days.append(Day(id: id, title: day.map(title.text) ?? (meeting.day.isEmpty ? "Undated" : meeting.day), meetings: [meeting]))
            }
        }
        return days
    }

    private static func date(of meeting: ListedMeeting, _ calendar: Calendar) -> Date? {
        if let started = meeting.started { return started }
        let parts = meeting.day.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return nil }
        let components = DateComponents(calendar: calendar, year: year, month: month, day: day)
        return components.isValidDate ? components.date : nil
    }
}

/// "Today", "Yesterday", else the weekday and the date as this Mac writes them, with the year only when it isn't this one.
struct DayTitle {
    private let now: Date, calendar: Calendar
    private let thisYear: DateFormatter, anotherYear: DateFormatter

    init(now: Date, calendar: Calendar, locale: Locale, weekday: String = "EEEE") {
        self.now = now
        self.calendar = calendar
        func formatter(_ template: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter
        }
        thisYear = formatter("\(weekday)dMMMM")
        anotherYear = formatter("\(weekday)dMMMMy")
    }

    func text(_ day: Date) -> String { relative(day) ?? date(day) }

    func relative(_ day: Date) -> String? {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) else { return nil }
        return "Yesterday"
    }

    func date(_ day: Date) -> String {
        (calendar.component(.year, from: day) == calendar.component(.year, from: now) ? thisYear : anotherYear).string(from: day)
    }
}
