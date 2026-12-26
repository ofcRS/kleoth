import Foundation

/// A meeting that records or is being saved, as the window and the menu show it.
public struct LiveCall: Sendable, Equatable, Identifiable {
    public var folder: URL
    public var since: Date
    /// After Stop, until the meeting is listed.
    public var isSaving = false
    /// "Zoom", else the app's name.
    public var app: String?
    public var event: CalendarEventFacts?

    public init(folder: URL, since: Date) {
        self.folder = folder
        self.since = since
    }

    /// The folder's standardized path. Foundation takes `/private` away only while the folder exists, and the id has to outlive it.
    public var id: String { Self.id(folder) }
    public static func id(_ folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        return ["/private/var/", "/private/tmp/"].contains { path.hasPrefix($0) } ? String(path.dropFirst(8)) : path
    }

    public var people: [String] {
        (event?.participants ?? []).map(Summarizer.participantName).filter { !$0.isEmpty }
    }

    public var title: String { title(calendar: .current, locale: .current) }
    /// "Since 15:30 · Zoom · Odile, Bram".
    public var line: String { line(calendar: .current, locale: .current) }
    /// The same without the people.
    public var shortLine: String { line(people: [], calendar: .current, locale: .current) }

    func title(calendar: Calendar, locale: Locale) -> String {
        event?.title ?? MeetingText.callTitle(MenuText.time(since, calendar: calendar, locale: locale))
    }

    func line(calendar: Calendar, locale: Locale) -> String { line(people: people, calendar: calendar, locale: locale) }

    private func line(people: [String], calendar: Calendar, locale: Locale) -> String {
        MeetingText.callLine(since: MenuText.time(since, calendar: calendar, locale: locale), app: app, people: people)
    }
}
