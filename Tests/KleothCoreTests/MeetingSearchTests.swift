import Testing
import Foundation
@testable import KleothCore

/// Full-text search over the meetings folder (meetings-MCP design §4):
/// words, base forms, phrases, prefixes, ranking, snippets and the cache.
/// Invented meetings only.
@Suite struct MeetingSearchTests {
    static let russianLemmas = SearchText.hasLemmas(for: .russian)
    static let englishLemmas = SearchText.hasLemmas(for: .english)

    /// Three meetings: a budget meeting (Russian title and summary, mixed
    /// transcript), a sync about the budget and a migration, and one about nothing.
    private func library() throws -> LibraryFixture {
        let fixture = try LibraryFixture()
        try fixture.meeting(
            "meeting-2026-04-01-100000", title: "Квартальный бюджет", startedAt: "2026-04-01T12:00:00Z",
            participants: ["Alice Example"],
            summary: LibraryFixture.summary(
                tldr: "Обсудили бюджет на следующий квартал.",
                actionItems: [("You", "Отправить смету", "пятница")]),
            turns: [
                .init(speaker: "speaker_0", start: 0, text: "Давайте начнём с бюджета"),
                .init(speaker: "speaker_1", start: 30, text: "Migration of the database is scheduled for spring"),
                .init(speaker: "speaker_0", start: 65, text: "the meetings went well"),
            ],
            speakers: ["speaker_0": "You", "speaker_1": "Alice Example"])
        try fixture.meeting(
            "meeting-2026-04-02-100000", title: "Weekly sync", startedAt: "2026-04-02T12:00:00Z",
            turns: [
                .init(speaker: "speaker_0", start: 0, text: "we discussed the budget for the migration"),
                .init(speaker: "speaker_1", start: 12, text: "встречи переносим на пятницу"),
            ])
        try fixture.meeting(
            "meeting-2026-04-03-100000", title: "Random chat", startedAt: "2026-04-03T12:00:00Z",
            turns: [.init(speaker: "speaker_0", start: 0, text: "nothing relevant here at all")])
        return fixture
    }

    private func ids(_ response: MeetingSearchResponse) -> [String] { response.results.map(\.id) }

    // MARK: Words

    @Test func tokensAndFolding() {
        #expect(SearchText.tokens("e-mail café, Ёлка 2026!") == ["e", "mail", "café", "Ёлка", "2026"])
        #expect(SearchText.fold("Ёлка") == "елка")
        #expect(SearchText.fold("Café NAÏVE") == "cafe naive")
        #expect(SearchText.fold("Йогурт") == "йогурт")
        // A decomposed й (и + combining breve) folds like the composed one.
        #expect(SearchText.fold("и\u{0306}ога") == "йога")
        #expect(SearchText.tokens(String(repeating: "x", count: 60) + " ok") == ["ok"])
    }

    @Test func queryTermsPhrasesAndPrefixes() {
        let lemmatizer = Lemmatizer()
        let query = SearchQuery.parse("budget \"the database\" migr* x* «один»", lemmatizer: lemmatizer)
        #expect(query.terms.map(\.display) == ["budget", "the database", "migr*", "x", "один"])
        if case .phrase(_, let words) = query.terms[1] { #expect(words.count == 2) } else { Issue.record("not a phrase") }
        if case .prefix(_, let folded) = query.terms[2] { #expect(folded == "migr") } else { Issue.record("not a prefix") }
        // A one-letter prefix is a plain word; repeats count once; twelve terms at most.
        #expect(SearchQuery.parse("budget Budget", lemmatizer: lemmatizer).terms.count == 1)
        let many = (1...20).map { "word\($0)" }.joined(separator: " ")
        #expect(SearchQuery.parse(many, lemmatizer: lemmatizer).terms.count == SearchQuery.maxTerms)
        #expect(SearchQuery.parse("  … !! ", lemmatizer: lemmatizer).isEmpty)
    }

    @Test(.enabled(if: MeetingSearchTests.russianLemmas)) func russianWordsMatchInAnyForm() throws {
        let lemmatizer = Lemmatizer()
        #expect(lemmatizer.lemma("бюджета") == lemmatizer.lemma("бюджет"))
        #expect(lemmatizer.lemma("встречи") == lemmatizer.lemma("встреча"))
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        // "бюджету" appears nowhere as typed: its base form finds the title, summary and transcript.
        let budget = index.search("бюджету")
        #expect(ids(budget) == ["meeting-2026-04-01-100000"])
        let hits = try #require(budget.results.first).hits
        #expect(hits.first?.kind == .title)
        #expect(budget.results.first?.totalHits == 3)
        #expect(ids(index.search("встреча")) == ["meeting-2026-04-02-100000"])
    }

    @Test(.enabled(if: MeetingSearchTests.englishLemmas)) func englishWordsMatchInAnyForm() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        #expect(ids(index.search("meeting")) == ["meeting-2026-04-01-100000"])
        #expect(ids(index.search("discuss")) == ["meeting-2026-04-02-100000"])
    }

    @Test func moreTermsRankFirstThenWhereTheyMatch() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        // Only the sync has both words; the budget meeting has one.
        let response = index.search("budget migration")
        #expect(ids(response) == ["meeting-2026-04-02-100000", "meeting-2026-04-01-100000"])
        #expect(response.results[0].matchedTerms == ["budget", "migration"])
        #expect(response.results[1].matchedTerms == ["migration"])
        #expect(response.matchingMeetings == 2)
        #expect(response.searchedMeetings == 3)
        // A title match outranks a transcript match of the same word.
        try fixture.meeting("meeting-2026-04-04-100000", title: "Migration plan", startedAt: "2026-04-04T12:00:00Z")
        #expect(index.search("migration").results.first?.id == "meeting-2026-04-04-100000")
    }

    @Test func phrasesMustBeTogetherAndPrefixesMatchStarts() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        #expect(ids(index.search("\"the database\"")) == ["meeting-2026-04-01-100000"])
        #expect(ids(index.search("\"database the\"")).isEmpty)
        #expect(Set(ids(index.search("migr*"))) == ["meeting-2026-04-01-100000", "meeting-2026-04-02-100000"])
        #expect(ids(index.search("zzzz")).isEmpty)
        #expect(index.search("   ").terms.isEmpty)
    }

    @Test func snippetsSaySpeakerTimeAndWhichWords() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let result = try #require(fixture.index().search("database").results.first)
        let hit = try #require(result.hits.first)
        #expect(hit.kind == .transcript)
        #expect(hit.speaker == "Alice Example")
        #expect(hit.start == 30)
        let characters = Array(hit.snippet)
        #expect(hit.matches.map { String(characters[$0]) } == ["database"])

        // A long row is cut around the match, with … where cut.
        let long = (0..<80).map { "filler\($0)" }.joined(separator: " ") + " needle " + (0..<80).map { "tail\($0)" }.joined(separator: " ")
        try fixture.meeting("meeting-2026-04-05-100000", turns: [.init(speaker: "speaker_0", start: 7, text: long)])
        let cut = try #require(fixture.index().search("needle").results.first?.hits.first)
        #expect(cut.snippet.hasPrefix("…") && cut.snippet.hasSuffix("…"))
        #expect(cut.snippet.count < 260)
        #expect(cut.matches.map { String(Array(cut.snippet)[$0]) } == ["needle"])
    }

    @Test func filtersAndLimits() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        let since = MeetingFilter.parseBound("2026-04-02", endOfDay: false)
        let filtered = index.search("migration", options: MeetingSearchOptions(filter: MeetingFilter(since: since)))
        #expect(ids(filtered) == ["meeting-2026-04-02-100000"])
        #expect(filtered.searchedMeetings == 2)
        let people = index.search("migration", options: MeetingSearchOptions(filter: MeetingFilter(participant: "alice")))
        #expect(ids(people) == ["meeting-2026-04-01-100000"])
        let one = index.search("migration", options: MeetingSearchOptions(limit: 1, hitsPerMeeting: 0))
        #expect(one.results.count == 1)
        #expect(one.matchingMeetings == 2)
        #expect(one.results[0].hits.isEmpty)
    }

    // MARK: Cache

    @Test func cacheIsRebuiltOnlyForWhatChanged() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        // Not meetings: never indexed, never retried while unchanged.
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("empty-folder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("context"), withIntermediateDirectories: true)

        let first = index.refresh()
        #expect(first.meetings == 3 && first.rebuilt == 3 && first.removed == 0)
        let second = index.refresh()
        #expect(second.meetings == 3 && second.rebuilt == 0)

        // A new summary: that meeting only.
        let sync = fixture.root.appendingPathComponent("meeting-2026-04-02-100000")
        try fixture.write(LibraryFixture.summary(tldr: "A brand new conclusion about kiwis."), to: sync.appendingPathComponent("summary.json"))
        #expect(index.refresh().rebuilt == 1)
        #expect(ids(index.search("kiwis")) == ["meeting-2026-04-02-100000"])

        // A meeting gone: its cache file goes too.
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("meeting-2026-04-03-100000"))
        let pruned = index.refresh()
        #expect(pruned.removed == 1 && pruned.meetings == 2)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.cache.path).filter { $0.hasSuffix(".idx") }
        #expect(files.count == 2)

        // A damaged cache file is rebuilt, never trusted.
        let damaged = fixture.cache.appendingPathComponent("meeting-2026-04-01-100000.idx")
        try Data("KLEOTH-SEARCH 1\n{broken\n".utf8).write(to: damaged)
        #expect(index.refresh().rebuilt == 1)
        #expect(ids(index.search("database")) == ["meeting-2026-04-01-100000"])

        // Deleting the whole cache loses nothing.
        try FileManager.default.removeItem(at: fixture.cache)
        #expect(index.refresh().rebuilt == 2)
        #expect(ids(index.search("database")) == ["meeting-2026-04-01-100000"])
    }

    @Test func aMeetingWithoutTranscriptIsFoundByTitleAndPeople() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting("meeting-2026-05-01-100000", title: "Hiring loop", participants: ["Carol Test"], audio: 4_096)
        let index = fixture.index()
        #expect(index.search("hiring").results.first?.hits.first?.kind == .title)
        #expect(index.search("carol").results.first?.hits.first?.kind == .people)
    }

    @Test func defaultCacheIsPerFolderUnderCaches() {
        let one = MeetingSearchIndex.defaultCacheDirectory(for: URL(fileURLWithPath: "/tmp/a/Kleoth"))
        let two = MeetingSearchIndex.defaultCacheDirectory(for: URL(fileURLWithPath: "/tmp/b/Kleoth"))
        #expect(one != two)
        #expect(one.path.contains("/Library/Caches/dev.kleoth.app/search-v1/"))
    }
}
