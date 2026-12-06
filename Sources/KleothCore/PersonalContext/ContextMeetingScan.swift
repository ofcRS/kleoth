import Foundation

/// A meeting as personal context sees it: who was in it, which series it
/// belongs to, and whether it has a summary to quote.
public struct ContextMeeting: Sendable {
    public var folder: URL
    public var title: String
    public var startedAt: Date?
    /// `yyyy-MM-dd`.
    public var day: String
    public var seriesKey: String?
    /// The other people: the calendar's (`MeetingContext.otherPeople`:
    /// declined ones out), else — the event lists nobody else, or there is no
    /// event — the stored participant names as name-only people.
    public var people: [MeetingAttendee]
    public var hasSummary: Bool

    public init(folder: URL, title: String, startedAt: Date?, day: String, seriesKey: String? = nil,
                people: [MeetingAttendee] = [], hasSummary: Bool = false) {
        self.folder = folder; self.title = title; self.startedAt = startedAt; self.day = day
        self.seriesKey = seriesKey; self.people = people; self.hasSummary = hasSummary
    }

    /// Built from a `meta.json` (the one on disk, or the one a summary is about to use).
    public init(folder: URL, metadata: MeetingMetadata, hasSummary: Bool) {
        let started = ContextMeetingScan.date(metadata.startedAt) ?? ContextMeetingScan.folderDate(folder.lastPathComponent)
        var people = metadata.context?.otherPeople ?? []
        // Everyone the event lists declined: nobody, not the names stored from it.
        if people.isEmpty, !(metadata.context?.listsOtherPeople ?? false) {
            people = metadata.participants
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { MeetingAttendee(name: $0, email: nil) }
        }
        let series = metadata.context?.calendarSeriesKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(folder: folder, title: metadata.title, startedAt: started,
                  day: metadata.date.isEmpty ? started.map(ContextMeetingScan.day) ?? "" : metadata.date,
                  seriesKey: series?.isEmpty == false ? series : nil, people: people, hasSummary: hasSummary)
    }

    /// An event with more people than this (an all-hands) makes no people
    /// files and links to no other meeting through its people.
    public static let largeMeeting = 15
    public var isLarge: Bool { people.count > Self.largeMeeting }

    public func has(_ person: MeetingAttendee) -> Bool { people.contains { $0.isSamePerson(as: person) } }
}

/// The small local listing personal context needs: every folder of the
/// output folder with a readable `meta.json`, newest first. Kept here, not in
/// `MeetingStore`, on purpose (another branch adds a general listing there).
/// Reads `meta.json` and checks for `summary.json`; nothing else.
public enum ContextMeetingScan {
    public static func scan(outputDir: URL) -> [ContextMeeting] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: outputDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let decoder = MeetingStore.makeDecoder()
        let meetings: [ContextMeeting] = entries.compactMap { folder in
            guard folder.lastPathComponent != PersonalContextFiles.folderName,
                  (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
                  let metadata = try? decoder.decode(MeetingMetadata.self, from: data)
            else { return nil }
            let hasSummary = fm.fileExists(atPath: folder.appendingPathComponent("summary.json").path)
            return ContextMeeting(folder: folder, metadata: metadata, hasSummary: hasSummary)
        }
        return sortedNewestFirst(meetings)
    }

    static func sortedNewestFirst(_ meetings: [ContextMeeting]) -> [ContextMeeting] {
        meetings.sorted { a, b in
            switch (a.startedAt, b.startedAt) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.folder.lastPathComponent > b.folder.lastPathComponent
            }
        }
    }

    // MARK: - Dates

    static func date(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: iso) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)
    }

    /// The start a `meeting-yyyy-MM-dd-HHmmss[-n]` folder name holds.
    static func folderDate(_ name: String) -> Date? {
        guard name.hasPrefix("meeting-") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: String(name.dropFirst("meeting-".count).prefix(17)))
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

extension URL {
    /// The same folder whatever the spelling: `.`/`..` resolved, a trailing
    /// slash or none (review round item 7).
    func isSameFolder(as other: URL) -> Bool {
        standardizedFileURL.path == other.standardizedFileURL.path
    }
}

/// Which earlier meetings a summary is told about (design §2.3, review round
/// §7): only meetings that everyone in this meeting was in (`qualifies`:
/// this meeting's people ⊆ the earlier one's), so no earlier meeting's text
/// reaches someone who was not in it. Ranked: the same calendar series first,
/// then meetings of exactly these people, then larger ones that included
/// them all; newest first within each. Only meetings that started before
/// this one and have a summary.
public enum EarlierMeetings {
    public static func pick(for current: ContextMeeting, among all: [ContextMeeting],
                            limit: Int = PersonalContextPrompt.earlierLimit)
        -> [(meeting: ContextMeeting, relation: PersonalContextEarlierMeeting.Relation)] {
        let candidates = before(current, among: all).filter { $0.hasSummary && qualifies($0, for: current) }
        let series = candidates.filter { current.seriesKey != nil && $0.seriesKey == current.seriesKey }
        // Outside a series, a meeting of nobody else (or of more than 15) says nothing about who this one is with.
        let others = current.people.isEmpty || current.isLarge ? [] : candidates.filter { candidate in
            !candidate.isLarge && !series.contains { $0.folder.isSameFolder(as: candidate.folder) }
        }
        let exact = others.filter { samePeople(current.people, $0.people) }
        let wider = others.filter { !samePeople(current.people, $0.people) }
        return Array((series.map { ($0, PersonalContextEarlierMeeting.Relation.series) }
                      + (exact + wider).map { ($0, PersonalContextEarlierMeeting.Relation.people) }).prefix(limit))
    }

    /// `earlier` may be quoted to `current`: every person of `current` (the
    /// user and declined attendees are never people) was in `earlier`, by
    /// `MeetingAttendee.identityKey`. A meeting of nobody else qualifies only
    /// against an occurrence of its own series that had nobody else either.
    public static func qualifies(_ earlier: ContextMeeting, for current: ContextMeeting) -> Bool {
        guard !current.people.isEmpty else {
            return current.seriesKey != nil && earlier.seriesKey == current.seriesKey && earlier.people.isEmpty
        }
        return everyone(current.people, wasIn: earlier.people)
    }

    /// The other meetings that started before `current`, newest first.
    static func before(_ current: ContextMeeting, among all: [ContextMeeting]) -> [ContextMeeting] {
        let cutoff = current.startedAt ?? .distantFuture
        return ContextMeetingScan.sortedNewestFirst(all.filter { other in
            !other.folder.isSameFolder(as: current.folder) && (other.startedAt.map { $0 < cutoff } ?? false)
        })
    }

    /// Each of `people` is in `meeting` (`MeetingAttendee.isSamePerson`).
    public static func everyone(_ people: [MeetingAttendee], wasIn meeting: [MeetingAttendee]) -> Bool {
        people.allSatisfy { person in meeting.contains { $0.isSamePerson(as: person) } }
    }

    /// The same people on both sides: each of `a` is in `b` and each of `b`
    /// is in `a`. Ranks an exact match before a larger meeting.
    public static func samePeople(_ a: [MeetingAttendee], _ b: [MeetingAttendee]) -> Bool {
        everyone(a, wasIn: b) && everyone(b, wasIn: a)
    }
}
