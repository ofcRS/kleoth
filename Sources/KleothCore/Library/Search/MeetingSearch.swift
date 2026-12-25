import Foundation

/// How a search is narrowed and how much it returns.
public struct MeetingSearchOptions: Sendable, Equatable {
    public var filter: MeetingFilter
    /// Meetings returned, best first.
    public var limit: Int
    /// Snippets per meeting, best first.
    public var hitsPerMeeting: Int
    /// About how many characters a snippet holds.
    public var snippetLength: Int
    /// Where a match counts, for the order and as a hit.
    public var kinds: Set<SearchRowKind>
    /// Only meetings that have every word of the query, each in any place.
    public var needsEveryTerm: Bool

    public init(filter: MeetingFilter = MeetingFilter(), limit: Int = 10, hitsPerMeeting: Int = 3, snippetLength: Int = 220,
                kinds: Set<SearchRowKind> = Set(SearchRowKind.allCases), needsEveryTerm: Bool = false) {
        self.filter = filter
        self.limit = limit
        self.hitsPerMeeting = hitsPerMeeting
        self.snippetLength = snippetLength
        self.kinds = kinds
        self.needsEveryTerm = needsEveryTerm
    }
}

/// The answers of one pass over the index.
public struct MeetingSearchGroups: Sendable {
    /// One for each group asked for, in that order.
    public var groups: [MeetingSearchResponse]
    /// Folder names of the meetings that have every word of the query, each in any place.
    public var withEveryTerm: Set<String>
}

/// One place in a meeting where the query matched.
public struct MeetingSearchHit: Sendable, Equatable {
    public var kind: SearchRowKind
    /// Who said it (transcript), whose item or highlight it is; nil otherwise.
    public var speaker: String?
    /// Seconds into the recording (transcript only).
    public var start: Double?
    /// The words around the match, `…` where cut.
    public var snippet: String
    /// The matched words in `snippet`, as character offsets.
    public var matches: [Range<Int>]
}

public struct MeetingSearchResult: Sendable, Equatable {
    /// The folder name.
    public var id: String
    public var directory: URL
    public var title: String
    public var date: String
    public var startedAt: Date?
    public var people: [String]
    public var score: Double
    /// The query terms found in this meeting, in query order.
    public var matchedTerms: [String]
    public var hits: [MeetingSearchHit]
    /// Places that matched, of which `hits` are the best.
    public var totalHits: Int
}

public struct MeetingSearchResponse: Sendable {
    public var terms: [String]
    public var results: [MeetingSearchResult]
    /// Meetings with any match (before `limit`).
    public var matchingMeetings: Int
    /// Meetings searched (after the filter).
    public var searchedMeetings: Int
    public var refresh: MeetingSearchIndex.RefreshReport
    public var seconds: Double
    public var cancelled = false
}

extension MeetingSearchIndex {
    /// Searches every meeting's title, people, summary and transcript for
    /// `text`, refreshing the cache first. Ranked by how many of the query's
    /// terms a meeting has, then BM25 (a match in the title, the people or the
    /// summary counts more than one in the transcript), then recency.
    ///
    /// `shouldStop` is asked between meetings while the cache is rebuilt and
    /// between passes: once it says yes the search ends with `cancelled` set
    /// and no results (what was rebuilt so far stays in the cache).
    public func search(
        _ text: String,
        options: MeetingSearchOptions = MeetingSearchOptions(),
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) -> MeetingSearchResponse {
        run(text, groups: [options], progress: progress, shouldStop: shouldStop).groups[0]
    }

    /// Several groups for one look at the files and one count: three searches take three times as long. All are narrowed by the
    /// first one's filter. Nil when it was told to stop.
    public func search(
        _ text: String, groups: [MeetingSearchOptions], progress: (@Sendable (Int, Int) -> Void)? = nil,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) -> MeetingSearchGroups? {
        let answer = run(text, groups: groups, progress: progress, shouldStop: shouldStop)
        return answer.groups.contains(where: \.cancelled) ? nil : answer
    }

    private func run(
        _ text: String, groups: [MeetingSearchOptions], progress: (@Sendable (Int, Int) -> Void)?, shouldStop: @escaping @Sendable () -> Bool
    ) -> MeetingSearchGroups {
        let began = Date()
        let (entries, report) = refreshEntries(progress: progress, shouldStop: shouldStop)
        let query = SearchQuery.parse(text, lemmatizer: Lemmatizer())
        let plans = query.terms.map(TermPlan.init)
        var response = MeetingSearchResponse(
            terms: query.terms.map(\.display), results: [], matchingMeetings: 0,
            searchedMeetings: 0, refresh: report, seconds: 0)
        func done(_ all: [MeetingSearchResponse]? = nil, everywhere: Set<String> = []) -> MeetingSearchGroups {
            var all = all ?? groups.map { _ in response }
            for index in all.indices { all[index].seconds = Date().timeIntervalSince(began) }
            return MeetingSearchGroups(groups: all, withEveryTerm: everywhere)
        }
        func stopped() -> MeetingSearchGroups {
            response.cancelled = true
            return done()
        }
        if report.stopped || shouldStop() { return stopped() }
        guard !plans.isEmpty else { return done() }

        // Pass 1: which meetings have each term at all (their vocabulary line).
        let filter = groups.first?.filter ?? MeetingFilter()
        let searched = filter.isEmpty ? entries : entries.filter { entry in
            let header = entry.header
            let day = header.started.map { Date(timeIntervalSince1970: $0) } ?? MeetingFilter.day(header.date)
            return filter.matches(day: day, people: header.people, title: header.title)
        }
        let presence = Parallel.map(searched) { entry in
            entry.data.withUnsafeBytes { raw in plans.map { $0.needlesPresent(raw, entry.vocabulary) } }
        }
        var documentFrequency = [Int](repeating: 0, count: plans.count)
        var candidates: [(entry: SearchEntry, needles: [[Int]])] = []
        for (entry, needles) in zip(searched, presence) {
            for (index, present) in needles.enumerated() where !present.isEmpty { documentFrequency[index] += 1 }
            if needles.contains(where: { !$0.isEmpty }) { candidates.append((entry, needles)) }
        }
        response.searchedMeetings = searched.count
        let count = Double(max(searched.count, 1))
        let idf = documentFrequency.map { log(1 + (count - Double($0) + 0.5) / (Double($0) + 0.5)) }
        let totalTokens = searched.reduce(0) { $0 + $1.header.tokens }
        let averageLength = max(1, Double(totalTokens) / count)

        if shouldStop() { return stopped() }

        // Pass 2: count the terms in those meetings' base-form sections.
        let counted = Parallel.map(candidates) { Counted($0.entry, needles: $0.needles, plans: plans) }.filter { !$0.rows.isEmpty }
        let everyTerm = Set(plans.indices)
        let everywhere = Set(counted.lazy.filter { Set($0.matchedTerms) == everyTerm }.map(\.entry.folder))

        var answers: [MeetingSearchResponse] = []
        for options in groups {
            if shouldStop() { return stopped() }
            var scored = counted.compactMap { meeting in
                options.needsEveryTerm && !everywhere.contains(meeting.entry.folder)
                    ? nil : meeting.scored(options.kinds, idf: idf, averageLength: averageLength)
            }
            scored.sort { lhs, rhs in
                if lhs.matchedTerms.count != rhs.matchedTerms.count { return lhs.matchedTerms.count > rhs.matchedTerms.count }
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return (lhs.entry.header.started ?? 0) > (rhs.entry.header.started ?? 0)
            }

            // Pass 3: snippets, for the meetings returned only.
            var answer = response
            answer.matchingMeetings = scored.count
            answer.results = scored.prefix(max(0, options.limit)).map { meeting in
                let header = meeting.entry.header
                return MeetingSearchResult(
                    id: meeting.entry.folder,
                    directory: library.root.appendingPathComponent(meeting.entry.folder, isDirectory: true),
                    title: header.title,
                    date: header.date,
                    startedAt: header.started.map { Date(timeIntervalSince1970: $0) },
                    people: header.people,
                    score: meeting.score,
                    matchedTerms: meeting.matchedTerms.map { plans[$0].term.display },
                    hits: hits(meeting, plans: plans, idf: idf, options: options),
                    totalHits: meeting.rows.count
                )
            }
            answers.append(answer)
        }
        return done(answers, everywhere: everywhere)
    }

    /// One meeting's matches for a group.
    private struct ScoredMeeting {
        var entry: SearchEntry
        var score: Double
        /// Indices into the query's terms, in query order: those the meeting has, in any kind of row.
        var matchedTerms: [Int]
        /// Matched rows in order: the row's index and a bit per term matched in it.
        var rows: [(index: Int, terms: UInt16)]
    }

    /// One meeting's matches in every kind of row.
    private struct Counted: Sendable {
        var entry: SearchEntry
        /// By term, then by kind.
        var counts: [[SearchRowKind: Int]]
        var rows: [(index: Int, terms: UInt16, kind: SearchRowKind)] = []

        var matchedTerms: [Int] { counts.indices.filter { !counts[$0].isEmpty } }

        init(_ entry: SearchEntry, needles: [[Int]], plans: [TermPlan]) {
            self.entry = entry
            var counts = [[SearchRowKind: Int]](repeating: [:], count: plans.count)
            var rows: [(index: Int, terms: UInt16, kind: SearchRowKind)] = []
            MeetingSearchIndex.count(entry, needles, plans, &counts, &rows)
            self.counts = counts
            self.rows = rows
        }

        func scored(_ kinds: Set<SearchRowKind>, idf: [Double], averageLength: Double) -> ScoredMeeting? {
            let rows = rows.filter { kinds.contains($0.kind) }.map { (index: $0.index, terms: $0.terms) }
            guard !rows.isEmpty else { return nil }
            let k1 = 1.2, b = 0.75
            let length = Double(max(entry.header.tokens, 1))
            var score = 0.0
            for (term, counts) in counts.enumerated() {
                let tf = counts.reduce(0) { kinds.contains($1.key) ? $0 + Double($1.value) * $1.key.weight : $0 }
                guard tf > 0 else { continue }
                score += idf[term] * tf * (k1 + 1) / (tf + k1 * (1 - b + b * length / averageLength))
            }
            return ScoredMeeting(entry: entry, score: score, matchedTerms: matchedTerms, rows: rows)
        }
    }

    private static func count(
        _ entry: SearchEntry, _ needles: [[Int]], _ plans: [TermPlan],
        _ counts: inout [[SearchRowKind: Int]], _ rows: inout [(index: Int, terms: UInt16, kind: SearchRowKind)]
    ) {
        entry.data.withUnsafeBytes { raw in
            let lineStarts = ByteSearch.lineStarts(in: raw, range: entry.forms)
            guard !lineStarts.isEmpty else { return }
            var masks = [UInt16](repeating: 0, count: lineStarts.count)
            var kinds = [SearchRowKind?](repeating: nil, count: lineStarts.count)
            func row(containing offset: Int) -> Int {
                var low = 0, high = lineStarts.count - 1
                while low < high {
                    let middle = (low + high + 1) / 2
                    if lineStarts[middle] <= offset { low = middle } else { high = middle - 1 }
                }
                return low
            }
            for (termIndex, plan) in plans.enumerated() {
                for needleIndex in needles[termIndex] {
                    let needle = plan.rowNeedles[needleIndex]
                    ByteSearch.forEachOccurrence(of: needle, in: raw, range: entry.forms) { offset in
                        // A second base form counts only when the token's own did not match (one match per word).
                        if let primary = TermPlan.primary(before: offset, in: raw, lowerBound: entry.forms.lowerBound),
                           plan.firstWordMatches(primary) {
                            return
                        }
                        // A phrase: its other words must follow (the needle's closing space opens the next token).
                        if plan.isPhrase, !plan.followsFirstWord(raw, at: offset + needle.count - 1, limit: entry.forms.upperBound) {
                            return
                        }
                        let index = row(containing: offset)
                        guard let kind = SearchRowKind(byte: raw[lineStarts[index]]) else { return }
                        counts[termIndex][kind, default: 0] += 1
                        kinds[index] = kind
                        masks[index] |= 1 << UInt16(termIndex)
                    }
                }
            }
            for (index, mask) in masks.enumerated() where mask != 0 { kinds[index].map { rows.append((index, mask, $0)) } }
        }
    }

    /// The best rows of a meeting as snippets: most terms, then weight (where
    /// the row is × the terms' rarity), then order.
    private func hits(
        _ meeting: ScoredMeeting, plans: [TermPlan], idf: [Double], options: MeetingSearchOptions
    ) -> [MeetingSearchHit] {
        guard options.hitsPerMeeting > 0 else { return [] }
        let entry = meeting.entry
        return entry.data.withUnsafeBytes { raw -> [MeetingSearchHit] in
            let formStarts = ByteSearch.lineStarts(in: raw, range: entry.forms)
            let ranked = meeting.rows.map { row -> (index: Int, count: Int, weight: Double) in
                let kind = row.index < formStarts.count ? SearchRowKind(byte: raw[formStarts[row.index]]) : nil
                var rarity = 0.0
                for term in plans.indices where row.terms & (1 << UInt16(term)) != 0 { rarity += idf[term] }
                return (row.index, row.terms.nonzeroBitCount, (kind?.weight ?? 1) * rarity)
            }
            let chosen = ranked.sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                return lhs.index < rhs.index
            }.prefix(options.hitsPerMeeting).map(\.index)
            let textStarts = ByteSearch.lineStarts(in: raw, range: entry.texts)
            return chosen.compactMap { index -> MeetingSearchHit? in
                guard index < formStarts.count, index < textStarts.count,
                      let kind = SearchRowKind(byte: raw[formStarts[index]]) else { return nil }
                let lemmas = Self.lemmas(of: ByteSearch.line(at: formStarts[index], in: raw, upTo: entry.forms.upperBound))
                var matchedTokens: [Range<Int>] = []
                for plan in plans {
                    var position = 0
                    while position < lemmas.count {
                        if let length = plan.match(lemmas, at: position) {
                            matchedTokens.append(position..<(position + length))
                            position += length
                        } else {
                            position += 1
                        }
                    }
                }
                let fields = ByteSearch.line(at: textStarts[index], in: raw, upTo: entry.texts.upperBound)
                    .split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard fields.count == 3 else { return nil }
                let (snippet, matches) = Snippet.make(String(fields[2]), matchedTokens: matchedTokens, length: options.snippetLength)
                return MeetingSearchHit(
                    kind: kind,
                    speaker: fields[1].isEmpty ? nil : String(fields[1]),
                    start: fields[0] == "-" ? nil : Double(fields[0]),
                    snippet: snippet,
                    matches: matches)
            }
        }
    }

    /// The base forms of a base-form line (`<kind>\t a b c `), one group per
    /// token: its own form, then any second one.
    private static func lemmas(of line: Substring) -> [[Substring]] {
        guard let tab = line.firstIndex(of: "\t") else { return [] }
        var groups: [[Substring]] = []
        var joinNext = false
        for form in line[line.index(after: tab)...].split(separator: " ") {
            if form == SearchEntryFormat.alternateToken {
                joinNext = !groups.isEmpty
                continue
            }
            if joinNext {
                groups[groups.count - 1].append(form)
                joinNext = false
            } else {
                groups.append([form])
            }
        }
        return groups
    }
}

/// A query term as bytes to look for.
struct TermPlan {
    let term: SearchQuery.Term
    /// Each occurrence of one of these in the base-form section is one match
    /// (a phrase: of its first word, checked further). Also looked for in a
    /// meeting's vocabulary line first.
    let rowNeedles: [[UInt8]]
    /// A phrase's other words: the meeting's vocabulary needs one form of each.
    private let otherWords: [[[UInt8]]]

    var isPhrase: Bool {
        if case .phrase = term { return true }
        return false
    }

    init(_ term: SearchQuery.Term) {
        self.term = term
        func exact(_ forms: Set<String>) -> [[UInt8]] { forms.sorted().map { Array(" \($0) ".utf8) } }
        switch term {
        case .word(_, let forms):
            rowNeedles = exact(forms)
            otherWords = []
        case .prefix(_, let folded):
            rowNeedles = [Array(" \(folded)".utf8)]
            otherWords = []
        case .phrase(_, let words):
            rowNeedles = exact(words.first ?? [])
            otherWords = words.dropFirst().map(exact)
        }
    }

    /// Whether the phrase's other words come one after another from the
    /// space at `position` on, in the same base-form line. A token's second
    /// base form is stepped over, and matches as well as its own.
    func followsFirstWord(_ raw: UnsafeRawBufferPointer, at position: Int, limit: Int) -> Bool {
        guard let base = raw.baseAddress else { return false }
        func matches(_ needle: [UInt8], at cursor: Int) -> Bool {
            cursor >= 0 && cursor + needle.count <= limit
                && needle.withUnsafeBytes { memcmp(base + cursor, $0.baseAddress!, needle.count) == 0 }
        }
        var cursor = Self.skipAlternates(raw, from: position, limit: limit)
        for anyOf in otherWords {
            // The next token's own form, then its second one.
            var candidate = cursor
            var matchedEnd: Int?
            while true {
                if let needle = anyOf.first(where: { matches($0, at: candidate) }) {
                    matchedEnd = candidate + needle.count - 1
                    break
                }
                guard let tokenEnd = Self.nextSpace(raw, after: candidate, limit: limit),
                      Self.isAlternateMarker(raw, at: tokenEnd, limit: limit) else { break }
                candidate = tokenEnd + 2
            }
            guard let end = matchedEnd else { return false }
            cursor = Self.skipAlternates(raw, from: end, limit: limit)
        }
        return true
    }

    /// Whether ` \u{1F} ` starts at the space `position`.
    static func isAlternateMarker(_ raw: UnsafeRawBufferPointer, at position: Int, limit: Int) -> Bool {
        position + 2 < limit && raw[position + 1] == SearchEntryFormat.alternate && raw[position + 2] == 0x20
    }

    /// The next space after `position` (the end of the token after it), or nil at the line's end.
    static func nextSpace(_ raw: UnsafeRawBufferPointer, after position: Int, limit: Int) -> Int? {
        var index = position + 1
        while index < limit {
            let byte = raw[index]
            if byte == 0x20 { return index }
            if byte == 0x0A { return nil }
            index += 1
        }
        return nil
    }

    /// From the space ending a token, past any second base forms of it: the space ending the last one.
    static func skipAlternates(_ raw: UnsafeRawBufferPointer, from position: Int, limit: Int) -> Int {
        var cursor = position
        while isAlternateMarker(raw, at: cursor, limit: limit),
              let end = nextSpace(raw, after: cursor + 2, limit: limit) {
            cursor = end
        }
        return cursor
    }

    /// For a match at `offset` (its opening space) that is a token's second
    /// base form, the token's own form as ` form `; nil when the match is a
    /// token's own form.
    static func primary(before offset: Int, in raw: UnsafeRawBufferPointer, lowerBound: Int) -> ArraySlice<UInt8>? {
        // ` own \u{1F} second `: the marker sits right before the match's space.
        guard offset - 2 > lowerBound, raw[offset - 1] == SearchEntryFormat.alternate, raw[offset - 2] == 0x20 else {
            return nil
        }
        let end = offset - 2
        var start = end - 1
        while start > lowerBound, raw[start] != 0x20 { start -= 1 }
        guard raw[start] == 0x20, start < end - 1 else { return nil }
        return ArraySlice(UnsafeRawBufferPointer(rebasing: raw[start...end]))
    }

    /// Whether `token` (` form `) matches this term's (first) word.
    func firstWordMatches(_ token: ArraySlice<UInt8>) -> Bool {
        switch term {
        case .prefix:
            return rowNeedles.contains { token.starts(with: $0) }
        case .word, .phrase:
            return rowNeedles.contains { $0.elementsEqual(token) }
        }
    }

    /// The indices of `rowNeedles` a meeting's vocabulary line has; empty =
    /// the meeting cannot match this term.
    func needlesPresent(_ raw: UnsafeRawBufferPointer, _ range: Range<Int>) -> [Int] {
        let present = rowNeedles.indices.filter { ByteSearch.contains(rowNeedles[$0], in: raw, range: range) }
        guard !present.isEmpty else { return [] }
        for anyOf in otherWords where !anyOf.contains(where: { ByteSearch.contains($0, in: raw, range: range) }) {
            return []
        }
        return present
    }

    /// The number of tokens matched at `position`, or nil. Each token is its
    /// base forms (its own, then any second one).
    func match(_ lemmas: [[Substring]], at position: Int) -> Int? {
        func any(_ group: [Substring], in forms: Set<String>) -> Bool {
            group.contains { forms.contains(String($0)) }
        }
        switch term {
        case .word(_, let forms):
            return any(lemmas[position], in: forms) ? 1 : nil
        case .prefix(_, let folded):
            return lemmas[position].contains { $0.hasPrefix(folded) } ? 1 : nil
        case .phrase(_, let words):
            guard position + words.count <= lemmas.count else { return nil }
            for (offset, forms) in words.enumerated() where !any(lemmas[position + offset], in: forms) {
                return nil
            }
            return words.count
        }
    }
}

enum Snippet {
    /// About `length` characters of `text` around its first matched token,
    /// cut at spaces, with the matched words' character offsets in the result.
    /// `matchedTokens` are token indices (`SearchText.tokenRanges`).
    static func make(_ text: String, matchedTokens: [Range<Int>], length: Int) -> (String, [Range<Int>]) {
        let ranges = SearchText.tokenRanges(text)
        let matchedRanges: [Range<String.Index>] = matchedTokens.compactMap { tokens in
            guard tokens.lowerBound < ranges.count, tokens.upperBound <= ranges.count, !tokens.isEmpty else { return nil }
            return ranges[tokens.lowerBound].lowerBound..<ranges[tokens.upperBound - 1].upperBound
        }.sorted { $0.lowerBound < $1.lowerBound }
        guard text.count > length, let focus = matchedRanges.first else {
            return (text, offsets(of: matchedRanges, in: text, from: text.startIndex, shift: 0))
        }
        let lead = max(0, length / 3)
        var start = text.index(focus.lowerBound, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
        if start > text.startIndex, let space = text[start..<focus.lowerBound].firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        var end = text.index(start, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        if end < text.endIndex, let space = text[focus.upperBound..<end].lastIndex(where: \.isWhitespace) {
            end = space
        }
        if end < focus.upperBound { end = focus.upperBound }
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        let body = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        let visible = matchedRanges.filter { $0.lowerBound >= start && $0.upperBound <= end }
        let leadingTrim = text[start..<end].prefix { $0 == " " }.count
        return (prefix + body + suffix, offsets(of: visible, in: text, from: start, shift: prefix.count - leadingTrim))
    }

    private static func offsets(of ranges: [Range<String.Index>], in text: String, from origin: String.Index, shift: Int) -> [Range<Int>] {
        ranges.map { range in
            let lower = text.distance(from: origin, to: range.lowerBound) + shift
            return lower..<(lower + text.distance(from: range.lowerBound, to: range.upperBound))
        }
    }
}
