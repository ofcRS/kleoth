import Foundation

/// What is found on an open meeting's page: every match in the page's order, the current one, and where the page goes.
public struct PageFind: Sendable, Equatable {
    /// A text of the page. Tasks, checks and people are counted as the page lists them, turns as in `transcript.json`.
    public enum Place: Hashable, Sendable {
        case title, summary, task(Int), owner(Int), due(Int), say(Int), detail(Int), overview, said(person: Int, line: Int), turn(Int)

        /// What a found row of the index stands for.
        fileprivate var kind: SearchRowKind? {
            switch self {
            case .title: .title
            case .summary: .tldr
            case .task, .owner, .due: .actionItem
            case .say, .detail: nil
            case .overview: .overview
            case .said: .highlight
            case .turn: .transcript
            }
        }
    }

    public struct Match: Hashable, Sendable {
        public var place: Place
        /// UTF-16 offsets in the text of the place.
        public var range: Range<Int>
    }

    public struct Mark: Hashable, Sendable {
        public var range: Range<Int>
        public var isCurrent: Bool

        public init(range: Range<Int>, isCurrent: Bool) {
            self.range = range
            self.isCurrent = isCurrent
        }
    }

    /// A row of the find panel that is opened.
    public struct Hit: Sendable, Equatable, Hashable {
        public var kind: SearchRowKind
        public var speaker: String?
        /// The index keeps two decimals.
        public var start: Double?
        /// The words that were shown, with a … where they were cut.
        public var words: String

        public init(kind: SearchRowKind, speaker: String? = nil, start: Double? = nil, words: String) {
            self.kind = kind
            self.speaker = speaker
            self.start = start
            self.words = words
        }

        public init(_ hit: MeetingSearchHit) { self.init(kind: hit.kind, speaker: hit.speaker, start: hit.start, words: hit.snippet) }
    }

    public struct Part: Sendable, Equatable {
        public var place: Place
        /// As it is shown.
        public var text: String
        var speaker: String?
        var start: Double?
        /// Looked in instead of `text`: a match marks all of `text`. The page says "You" for the user's name.
        var name: String?
        /// The index's row, when it isn't `text`.
        var row: String?
    }

    /// Which match is the current one at first.
    public enum Start: Sendable, Equatable {
        /// The first from this turn on, or of the whole page.
        case first(fromTurn: Int?)
        case hit(Hit)
        /// The same one again, or the next after it: the page was read again.
        case keep(Match?)
    }

    public let matches: [Match]
    public private(set) var current: Int?
    /// Where a hit stands that has nothing to mark there.
    public let opened: Place?
    private let texts: [Place: String]

    public init(_ parts: [Part], marks: SearchMarks, start: Start) {
        var matches: [Match] = [], texts: [Place: String] = [:]
        for part in parts {
            let ranges = part.name.map { marks.ranges(in: $0).isEmpty ? [] : [0..<part.text.utf16.count] } ?? marks.ranges(in: part.text)
            guard !ranges.isEmpty else { continue }
            matches += ranges.map { Match(place: part.place, range: $0) }
            texts[part.place] = part.text
        }
        self.matches = matches
        self.texts = texts
        var opened: Place?
        switch start {
        case .first(let turn):
            current = turn.flatMap { turn in matches.firstIndex { if case .turn(let index) = $0.place { index >= turn } else { false } } }
                ?? (matches.isEmpty ? nil : 0)
        case .hit(let hit):
            let found = Self.find(hit, parts, matches)
            current = found.match ?? (found.place == nil && !matches.isEmpty ? 0 : nil)
            opened = found.match == nil ? found.place : nil
        case .keep(let match):
            current = match.flatMap { matches.firstIndex(of: $0) } ?? match.flatMap { match in
                let order = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1.place, $0) })
                guard let old = order[match.place] else { return nil }
                return matches.firstIndex { order[$0.place]! > old || $0.place == match.place && $0.range.lowerBound >= match.range.lowerBound }
            } ?? (matches.isEmpty ? nil : 0)
        }
        self.opened = opened
    }

    public var currentMatch: Match? { current.map { matches[$0] } }

    /// The next or the one before; around at the ends.
    public mutating func step(_ by: Int) {
        guard !matches.isEmpty else { return }
        guard let current else { return self.current = by > 0 ? 0 : matches.count - 1 }
        self.current = ((current + by) % matches.count + matches.count) % matches.count
    }

    /// Empty for a text that isn't the one that was searched.
    public func marks(at place: Place, in text: String) -> [Mark] {
        guard texts[place] == text else { return [] }
        let current = currentMatch
        return matches.lazy.filter { $0.place == place }.map { Mark(range: $0.range, isCurrent: $0 == current) }
    }

    /// The marks of each turn that has some.
    public var turns: [Int: [Mark]] {
        let current = currentMatch
        return matches.reduce(into: [:]) { turns, match in
            if case .turn(let index) = match.place { turns[index, default: []].append(Mark(range: match.range, isCurrent: match == current)) }
        }
    }

    // MARK: - The hit

    private static func find(_ hit: Hit, _ parts: [Part], _ matches: [Match]) -> (match: Int?, place: Place?) {
        let words = hit.words.trimmingCharacters(in: CharacterSet(charactersIn: "…").union(.whitespaces))
        guard let part = hit.kind == .transcript ? turn(hit, words, parts, matches) : holds(words, hit.kind, parts) else { return (nil, nil) }
        // A task is one row of the index and three texts here.
        let places: [Place] = if case .task(let index) = part.place { [part.place, .owner(index), .due(index)] } else { [part.place] }
        let from = part.row == nil ? offset(of: words, in: part.text) ?? 0 : 0
        let match = matches.firstIndex { $0.place == part.place && $0.range.lowerBound >= from }
            ?? places.lazy.compactMap { place in matches.firstIndex { $0.place == place } }.first
        return (match, part.place)
    }

    /// The text with these words.
    private static func holds(_ words: String, _ kind: SearchRowKind, _ parts: [Part]) -> Part? {
        let ofKind = parts.filter { $0.place.kind == kind && !$0.isBesideATask }
        return ofKind.first { offset(of: words, in: $0.row ?? $0.text) != nil } ?? ofKind.first
    }

    /// Of the turns with a match that speaker's, then the nearest in time, then the one with the words, then the first.
    private static func turn(_ hit: Hit, _ words: String, _ parts: [Part], _ matches: [Match]) -> Part? {
        let marked = Set(matches.map(\.place))
        var turns = parts.filter { $0.place.kind == .transcript && marked.contains($0.place) }
        // Renamed since: the time alone.
        if let speaker = hit.speaker, turns.contains(where: { $0.speaker == speaker }) { turns.removeAll { $0.speaker != speaker } }
        if let start = hit.start {
            func away(_ part: Part) -> Double { part.start.map { abs($0 - start) } ?? .infinity }
            let nearest = turns.map(away).min() ?? .infinity
            // Two decimals: turns of one moment are told apart by their words.
            turns.removeAll { away($0) > nearest + 0.01 }
        }
        return turns.first { offset(of: words, in: $0.text) != nil } ?? turns.first
    }

    /// In UTF-16. The index has spaces for tabs and line breaks.
    private static func offset(of words: String, in text: String) -> Int? {
        guard !words.isEmpty, let found = SearchEntryBuilder.clean(text).range(of: words, options: .literal) else { return nil }
        let clean = SearchEntryBuilder.clean(text)
        return text.prefix(clean.distance(from: clean.startIndex, to: found.lowerBound)).utf16.count
    }
}

private extension PageFind.Part {
    var isBesideATask: Bool {
        switch place {
        case .owner, .due: true
        default: false
        }
    }

    /// Found by what the summary wrote and by what is shown.
    init(_ place: PageFind.Place, shown: String, written: String) {
        self.init(place: place, text: shown, name: written == shown ? nil : "\(written) \(shown)")
    }
}

extension PageFind {
    /// The page's texts, in its order and as it shows them.
    public static func parts(
        title: String, summary: MeetingSummary?, checks: [CheckedAnswer], transcript: Transcript?, userNames: Set<String>
    ) -> [Part] {
        var parts = [Part(place: .title, text: title)]
        if let summary {
            parts.append(Part(place: .summary, text: summary.tldr.trimmingCharacters(in: .whitespacesAndNewlines)))
            for (index, item) in MeetingPageFacts.tasks(summary.actionItems).enumerated() {
                let due = item.due.map { $0.isEmpty ? "" : " (due \($0))" } ?? ""
                parts.append(Part(place: .task(index), text: MeetingPageFacts.task(item), row: "\(item.owner): \(item.task)\(due)"))
                let owner = MeetingPageFacts.owner(item.owner, userNames: userNames)
                if owner != .nobody { parts.append(.init(.owner(index), shown: MeetingText.owner(owner), written: item.owner)) }
                if let due = MeetingPageFacts.shownDue(item.due) { parts.append(.init(.due(index), shown: due, written: item.due ?? due)) }
            }
        }
        for (index, check) in checks.enumerated() {
            if let say = check.say { parts.append(Part(place: .say(index), text: say)) }
            if !check.detail.isEmpty { parts.append(Part(place: .detail(index), text: check.detail)) }
        }
        if let summary {
            if let overview = MeetingPageFacts.overview(summary.overview) {
                parts.append(Part(place: .overview, text: MeetingPageFacts.whole(overview)))
            }
            for (person, said) in MeetingPageFacts.said(summary.perSpeakerHighlights).enumerated() {
                parts += said.highlights.enumerated().map { Part(place: .said(person: person, line: $0), text: $1) }
            }
        }
        return parts + (transcript?.utterances ?? []).enumerated().map { index, turn in
            Part(place: .turn(index), text: turn.text, speaker: turn.speakerName ?? turn.speakerId, start: turn.start)
        }
    }

    /// The turn that stands about at `share` of the transcript's height, by the length of the texts.
    public static func turn(at share: Double, of turns: [Utterance]) -> Int? {
        guard !turns.isEmpty, share > 0 else { return nil }
        // Every turn has a name and room around it, about as high as 150 characters.
        let lengths = turns.map { Double($0.text.utf16.count) + 150 }
        var left = min(share, 1) * lengths.reduce(0, +)
        return lengths.firstIndex { left -= $0; return left < 0 } ?? turns.count - 1
    }
}
