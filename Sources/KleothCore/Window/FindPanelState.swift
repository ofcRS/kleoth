import Foundation

/// The find panel without a view: the rows of each group, which one is chosen, and what a late answer may change.
public struct FindPanelState: Sendable {
    /// What is known without the index. All of it newest first.
    public struct Facts: Sendable, Equatable {
        public enum Action: Sendable, Equatable { case record, stop }

        public var meetings: [ListedMeeting]
        public var dictations: [DictationLogEntry]
        public var recordings: [ScreenRecordingItem]
        /// Nil while a meeting starts or is saved: neither would work then.
        public var action: Action?
        /// The meetings' folder, when it can't be read.
        public var unreadable: String?

        public init(meetings: [ListedMeeting] = [], dictations: [DictationLogEntry] = [], recordings: [ScreenRecordingItem] = [],
                    action: Action? = .record, unreadable: String? = nil) {
            self.meetings = meetings
            self.dictations = dictations
            self.recordings = recordings
            self.action = action
            self.unreadable = unreadable
        }
    }

    public enum Group: Sendable, CaseIterable { case latest, meetings, said, written, dictations, recordings, actions }

    public enum Target: Sendable, Equatable {
        case meeting(ListedMeeting.ID), hit(ListedMeeting.ID, PageFind.Hit), dictation(DictationLogEntry.ID), recording(ScreenRecordingItem.ID)
        case record, stop
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var group: Group
        public var target: Target
        /// On the left: where in the meeting, or when it was dictated.
        public var time: String?
        public var text = FoundText("")
        /// The text is a name.
        public var isTitle = false
        public var line: FoundText?
        /// At the right.
        public var day: String?
        /// Found for the words before the ones typed now.
        public var isOlder = false
    }

    public enum ShowAll: Sendable, Equatable { case meetings(Int), dictations(Int), recordings(Int) }

    public struct Section: Sendable, Equatable, Identifiable {
        public var id: Group
        public var rows: [Row]
        public var showAll: ShowAll?
    }

    /// Instead of rows, or over them.
    public enum Note: Sendable, Equatable { case nothingFound(String), unreadable(String) }

    /// What the index is asked, in one go: titles, what was said, what was written.
    public static let asks: [MeetingSearchOptions] = [
        .init(limit: 4, hitsPerMeeting: 1, snippetLength: 140, kinds: [.title], needsEveryTerm: true),
        .init(limit: 4, hitsPerMeeting: 2, snippetLength: 140, kinds: [.transcript], needsEveryTerm: true),
        .init(limit: 2, hitsPerMeeting: 1, snippetLength: 140, kinds: [.people, .tldr, .overview, .actionItem, .highlight], needsEveryTerm: true),
    ]

    /// What was typed, without spaces around it. Empty also when there is no letter or digit in it.
    public private(set) var words = ""
    public private(set) var sections: [Section] = []
    public private(set) var chosen: Row.ID?
    private var hasMoved = false
    private var facts = Facts()
    /// Of `facts.meetings`: by their folders, and what `MeetingList.matching` looks in.
    private var known: [String: ListedMeeting] = [:], titles: [[PreparedText]] = []
    /// The meetings with `words` in title or day. Looked for once, not with every answer.
    private var titled: [ListedMeeting] = []
    private var answer: (words: String, found: MeetingSearchGroups)?
    /// Of the other two lists. `isCurrent`: they haven't changed since.
    private var listed: (words: String, isCurrent: Bool, found: FindPanelLists.Found)?
    private let calendar: Calendar, locale: Locale
    /// Of today. Making the formatters takes longer than all rows.
    private var dates: Dates?

    public init(calendar: Calendar = .current, locale: Locale = .current) {
        self.calendar = calendar
        self.locale = locale
    }

    // MARK: - What happens

    /// Whether the index is to be asked for `words`.
    public mutating func type(_ text: String, now: Date = Date()) -> Bool {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains(where: { $0.isLetter || $0.isNumber }) { text = "" }
        guard text != words else { return false }
        words = text
        hasMoved = false
        if words.isEmpty {
            answer = nil
            listed = nil
        }
        findTitles()
        build(now)
        return !words.isEmpty && facts.unreadable == nil
    }

    /// One for other words is dropped.
    public mutating func answered(_ found: MeetingSearchGroups, for words: String, now: Date = Date()) {
        guard words == self.words, !words.isEmpty else { return }
        answer = (words, found)
        build(now)
    }

    /// The same for dictations and screen recordings, which `FindPanelLists` finds.
    public mutating func listed(_ found: FindPanelLists.Found, for words: String, now: Date = Date()) {
        guard words == self.words, !words.isEmpty else { return }
        listed = (words, true, found)
        build(now)
    }

    /// Meetings that are new, gone or renamed, a recording that began or ended.
    public mutating func update(_ facts: Facts, now: Date = Date()) {
        if facts.dictations != self.facts.dictations || facts.recordings != self.facts.recordings {
            listed?.isCurrent = false
            // One that is gone doesn't wait for the new answer.
            listed?.found.dictations.removeAll { row in !facts.dictations.contains { $0.id == row.id } }
            listed?.found.recordings.removeAll { row in !facts.recordings.contains { $0.id == row.id } }
        }
        if facts.meetings != self.facts.meetings {
            known = Dictionary(facts.meetings.map { ($0.folder, $0) }, uniquingKeysWith: { first, _ in first })
            titles = facts.meetings.map { [PreparedText($0.title.lowercased()), PreparedText($0.day)] }
        }
        self.facts = facts
        findTitles()
        build(now)
    }

    private mutating func findTitles() {
        let text = PreparedText(words.lowercased())
        titled = words.isEmpty ? [] : zip(titles, facts.meetings).filter { $0.0.contains { $0.containsExactly(text) } }.map(\.1)
    }

    /// The ends don't go around.
    public mutating func move(_ by: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        hasMoved = true
        guard let place = rows.firstIndex(where: { $0.id == chosen }) else { return chosen = (by > 0 ? rows.first : rows.last)?.id }
        chosen = rows[min(max(0, place + by), rows.count - 1)].id
    }

    public mutating func choose(_ id: Row.ID) {
        guard rows.contains(where: { $0.id == id }) else { return }
        hasMoved = true
        chosen = id
    }

    // MARK: - What is shown

    public var rows: [Row] { sections.flatMap(\.rows) }
    public var chosenRow: Row? { rows.first { $0.id == chosen } }
    /// The index hasn't answered for `words` yet.
    public var isWaiting: Bool { !words.isEmpty && facts.unreadable == nil && answer?.words != words }

    /// Dictations and screen recordings are to be looked through for `words`.
    public var wantsLists: Bool { !words.isEmpty && !(listed.map { $0.words == words && $0.isCurrent } ?? false) }

    public var note: Note? {
        if let folder = facts.unreadable { return .unreadable(folder) }
        return !words.isEmpty && !isWaiting && !wantsLists && sections.allSatisfy { $0.id == .actions } ? .nothingFound(words) : nil
    }

    /// The meetings Show All lists, as the list finds them: with these folders' words.
    public var withEveryWord: Set<String> { answer.flatMap { $0.words == words ? $0.found.withEveryTerm : nil } ?? [] }

    /// Everything the chosen row says, for VoiceOver.
    public var spoken: String? {
        chosenRow.map { row in
            [WindowText.group(row.group), row.text.text, row.line?.text, row.day, row.time].compactMap { $0 }.joined(separator: ", ")
        }
    }

    // MARK: - Rows

    private mutating func build(_ now: Date) {
        let before = rows
        let dates = dates.flatMap { calendar.isDate($0.now, inSameDayAs: now) ? $0 : nil } ?? Dates(now: now, calendar: calendar, locale: locale)
        self.dates = dates
        sections = []
        if words.isEmpty {
            add(.latest, facts.meetings.prefix(5).map { row($0, .latest, dates) })
        } else {
            addMeetings(dates)
            if let found = listed?.found {
                let isOlder = wantsLists
                func rows(_ rows: [Row]) -> [Row] {
                    rows.map { row in
                        var row = row
                        row.isOlder = isOlder
                        return row
                    }
                }
                add(.dictations, rows(found.dictations.map { self.row($0, dates) }),
                    found.dictationCount > 2 ? .dictations(found.dictationCount) : nil)
                add(.recordings, rows(found.recordings.map { self.row($0, dates) }),
                    found.recordingCount > 1 ? .recordings(found.recordingCount) : nil)
            }
        }
        switch facts.action {
        case .record: add(.actions, [Row(id: "record", group: .actions, target: .record, text: FoundText(WindowText.recordMeeting))])
        case .stop: add(.actions, [Row(id: "stop", group: .actions, target: .stop, text: FoundText(WindowText.stopRecording))])
        case nil: break
        }
        choose(after: before)
    }

    private mutating func add(_ group: Group, _ rows: [Row], _ showAll: ShowAll? = nil) {
        if !rows.isEmpty { sections.append(Section(id: group, rows: rows, showAll: showAll)) }
    }

    private mutating func addMeetings(_ dates: Dates) {
        let isOlder = isWaiting
        let found = answer?.found.groups ?? []
        func results(_ index: Int) -> [(meeting: ListedMeeting, hits: [MeetingSearchHit])] {
            found.indices.contains(index) ? found[index].results.compactMap { result in known[result.id].map { ($0, result.hits) } } : []
        }

        let byPart = titled.prefix(4)
        var titles = byPart.map { row($0, .meetings, dates) }
        for (meeting, hits) in results(0) where titles.count < 4 && !byPart.contains(where: { $0.id == meeting.id }) {
            var row = row(meeting, .meetings, dates)
            // Renamed since: another title than the one that was found.
            if let hit = hits.first, hit.snippet == meeting.title { row.text = FoundText(hit) }
            row.isOlder = isOlder
            titles.append(row)
        }

        var ids: Set<String> = []
        func rows(_ index: Int, _ group: Group, _ make: (ListedMeeting, MeetingSearchHit) -> Row) -> [Row] {
            results(index).flatMap { meeting, hits in
                hits.map { hit in
                    var row = make(meeting, hit)
                    row.isOlder = isOlder
                    let id = row.id
                    var copy = 1
                    while !ids.insert(row.id).inserted {
                        copy += 1
                        row.id = "\(id)|\(copy)"
                    }
                    return row
                }
            }
        }
        let said = rows(1, .said) { meeting, hit in
            let speaker = hit.speaker.map { "\(SpeakerDisplay.name(id: $0, name: nil)): " } ?? ""
            return Row(id: "said|\(meeting.folder)|\(hit.start ?? -1)|\(hit.speaker ?? "")", group: .said, target: .hit(meeting.id, .init(hit)),
                       time: hit.start.map(ClockTime.text), text: FoundText(hit, after: speaker),
                       line: FoundText([meeting.title, dates.day(meeting)?.inSentence].compactMap { $0 }.joined(separator: ", ")))
        }
        let written = rows(2, .written) { meeting, hit in
            Row(id: "written|\(meeting.folder)|\(hit.kind.rawValue)", group: .written,
                target: hit.kind == .people ? .meeting(meeting.id) : .hit(meeting.id, .init(hit)),
                text: FoundText(meeting.title), isTitle: true, line: FoundText(hit, after: "\(WindowText.place(of: hit)): "), day: dates.day(meeting)?.text)
        }

        // What the list then shows. Not known before the index answered.
        let count = isOlder ? 0 : withEveryWord.union(titled.map(\.folder)).count { known[$0] != nil }
        var showAll: ShowAll? = count > 1 ? .meetings(count) : nil
        for (group, rows) in [(Group.meetings, titles), (.said, Array(said.prefix(4))), (.written, written)] where !rows.isEmpty {
            add(group, rows, showAll)
            showAll = nil
        }
    }

    private func row(_ meeting: ListedMeeting, _ group: Group, _ dates: Dates) -> Row {
        let people = meeting.facts?.people ?? []
        let line = MeetingRowText.line(time: meeting.started.map(dates.time), seconds: nil, people: people)
        return Row(id: "meeting|\(meeting.id)", group: group, target: .meeting(meeting.id), text: FoundText(meeting.title, part: words), isTitle: true,
                   line: line.isEmpty ? nil : FoundText(line), day: dates.day(meeting)?.text)
    }

    private func row(_ entry: DictationLogEntry, _ dates: Dates) -> Row {
        let text = entry.isPending ? WindowText.notTranscribed : DictationListing.preview(entry)
        let line = [entry.appName.flatMap { $0.isEmpty ? nil : $0 }, entry.date.map { dates.day($0).inSentence }].compactMap { $0 }.joined(separator: ", ")
        return Row(id: "dictation|\(entry.id)", group: .dictations, target: .dictation(entry.id), time: entry.date.map(dates.time),
                   text: FoundText(text, part: words, length: 140), line: FoundText(line.prefix(1).uppercased() + line.dropFirst(), part: words))
    }

    private func row(_ item: ScreenRecordingItem, _ dates: Dates) -> Row {
        let words = FoundText((item.record?.text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " "), part: words, length: 140)
        return Row(id: "recording|\(item.id)", group: .recordings, target: .recording(item.id), time: dates.time(item.recordedAt),
                   text: FoundText(item.displayTitle, part: self.words), isTitle: true, line: words.marks.isEmpty ? nil : words,
                   day: dates.day(item.recordedAt).text)
    }

    // MARK: - The choice

    /// The first one, until the user moves; then the same one, or the next when it is gone. An action is never chosen for the user,
    /// and neither is a row for older words: Return would record, or open something nobody asked for.
    private mutating func choose(after before: [Row]) {
        let rows = rows
        let free = rows.filter { $0.group != .actions && !$0.isOlder }
        guard hasMoved else { return chosen = free.first?.id }
        guard let chosen, !rows.contains(where: { $0.id == chosen }) else { return }
        guard let place = before.firstIndex(where: { $0.id == chosen }), before[place].group != .actions else { return self.chosen = nil }
        let left = Set(free.map(\.id))
        self.chosen = (before[place...].first { left.contains($0.id) } ?? before[..<place].last { left.contains($0.id) } ?? free.first)?.id
    }
}

/// A line of the panel with the found words, as UTF-16 offsets.
public struct FoundText: Sendable, Equatable {
    public var text: String
    public var marks: [Range<Int>] = []

    public init(_ text: String) { self.text = text }

    /// The words of the index's hit, behind a name. A row shows about 70 characters: the first match is among them.
    /// Without a name it is a title, which stays whole.
    public init(_ hit: MeetingSearchHit, after name: String? = nil) {
        let all = Array(hit.snippet)
        let matches = hit.matches.filter { $0.upperBound <= all.count }
        var from = 0
        if let name, let first = matches.first?.lowerBound, first > 30, name.count + first > 45 {
            from = first - 30
            // From a word's beginning.
            from = all[from..<first].firstIndex(of: " ").map { $0 + 1 } ?? from
        }
        let name = (name ?? "") + (from > 0 ? "…" : "")
        text = name + String(all[from...])
        marks = matches.map { match in
            let start = name.utf16.count + String(all[from..<match.lowerBound]).utf16.count
            return start..<(start + String(all[match]).utf16.count)
        }
    }

    /// Every place that holds `part`, and the text around the first one when it is longer than `length`.
    init(_ text: String, part: String, length: Int? = nil) {
        var shown = text
        if let length, text.count > length, !part.isEmpty, let first = text.range(of: part, options: .caseInsensitive) {
            let before = text.distance(from: text.startIndex, to: first.lowerBound)
            if before > length / 3 {
                // From a word's beginning.
                let from = text.index(first.lowerBound, offsetBy: -length / 3)
                let word = text[from..<first.lowerBound].firstIndex(of: " ").map { text.index(after: $0) } ?? first.lowerBound
                shown = "…" + text[word...]
            }
        }
        if let length, shown.count > length { shown = shown.prefix(length) + "…" }
        self.text = shown
        guard !part.isEmpty else { return }
        var from = shown.startIndex
        while let found = shown.range(of: part, options: .caseInsensitive, range: from..<shown.endIndex), !found.isEmpty {
            marks.append(Range(NSRange(found, in: shown))!)
            from = found.upperBound
        }
    }
}

/// How the panel writes a day and an hour.
private struct Dates {
    struct Day {
        var text: String
        /// "today", inside a line.
        var inSentence: String
    }

    let now: Date
    private let days: DayTitle, hours = DateFormatter()

    init(now: Date, calendar: Calendar, locale: Locale) {
        self.now = now
        days = DayTitle(now: now, calendar: calendar, locale: locale, weekday: "")
        hours.calendar = calendar
        hours.timeZone = calendar.timeZone
        hours.locale = locale
        hours.timeStyle = .short
        hours.dateStyle = .none
    }

    func time(_ date: Date) -> String { hours.string(from: date) }

    func day(_ date: Date) -> Day { Day(text: days.text(date), inSentence: days.relative(date)?.lowercased() ?? days.date(date)) }

    func day(_ meeting: ListedMeeting) -> Day? {
        meeting.started.map(day) ?? (meeting.day.isEmpty ? nil : Day(text: meeting.day, inSentence: meeting.day))
    }
}
