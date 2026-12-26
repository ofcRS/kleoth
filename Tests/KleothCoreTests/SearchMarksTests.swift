import Foundation
import Testing
@testable import KleothCore

@Suite struct SearchMarksTests {
    private func marked(_ query: String, _ text: String) -> [String] {
        SearchMarks(query).ranges(in: text).map { (text as NSString).substring(with: NSRange($0)) }
    }

    @Test(.enabled(if: MeetingSearchTests.englishLemmas)) func englishForms() {
        #expect(marked("launch", "The Launch: we launched it, two launches, lunch") == ["Launch", "launched", "launches"])
        #expect(marked("meetings", "one meeting") == ["meeting"])
    }

    @Test(.enabled(if: MeetingSearchTests.russianLemmas)) func russianForms() {
        #expect(marked("слот", "Слоты заняты, свободного слота нет, пять слотов") == ["Слоты", "слота", "слотов"])
        #expect(marked("ёлка", "две елки и Ёлка") == ["елки", "Ёлка"])
        #expect(marked("\"бюджет запуска\"", "Бюджета запуска нет. Бюджет есть, запуска нет.") == ["Бюджета запуска"])
    }

    @Test func theBeginningOfAWord() {
        #expect(marked("kick", "Kickoff on Monday, sidekick") == ["Kickoff"])
        #expect(marked("елк", "Ёлка") == ["Ёлка"])
        // One letter would mark half the page.
        #expect(marked("k", "Kickoff k") == ["k"])
        #expect(marked("deplo*", "we deployed the deployment") == ["deployed", "deployment"])
        // Of a phrase the last word, when it is typed.
        #expect(marked("\"the lens arr", "the lens arrives, the lenses, a lens arrives") == ["the lens arrives"])
    }

    @Test func wordsThatStandTogether() {
        #expect(marked("CI/CD", "CI and CD, then ci/cd again") == ["ci/cd"])
        #expect(marked("из-за", "из-за света, из дома за город") == ["из-за"])
        #expect(marked("ines budget", "Ines about a budget") == ["Ines", "budget"])
        // Both terms on one word: one mark.
        #expect(marked("light lighthouse", "a lighthouse") == ["lighthouse"])
        #expect(marked("\"lens arrives\" lens", "the lens arrives") == ["lens arrives"])
    }

    @Test func offsetsAreThoseOfTheText() {
        #expect(SearchMarks("lens").ranges(in: "🔭 the lens") == [7..<11])
        #expect(SearchMarks("йога").ranges(in: "и\u{0306}ога") == [0..<5])
    }

    @Test func nothingToLookFor() {
        for query in ["", "  ", "…!", "\"\""] {
            #expect(SearchMarks(query).isEmpty && SearchMarks(query).ranges(in: "… a lens").isEmpty)
        }
        #expect(SearchMarks("lens").ranges(in: "").isEmpty)
    }

    /// Whatever row the panel shows is marked on the page.
    @Test func whatTheIndexFoundIsMarked() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let texts = [
            "The launch budget holds, Ines said: launches in spring.", "Стали говорить о бюджете запуска, бюджеты из-за елки.",
            "CI/CD deployed e-mail, 5.14 and café", "Ёлка стоит. Елки тоже, встречи и Встреча", "meetings, meeting, met; Mark marks Marks",
        ]
        try fixture.meeting("meeting-2026-04-01-100000", title: "x", turns: texts.enumerated().map {
            .init(speaker: "speaker_\($0 % 2)", start: Double($0), text: $1)
        })
        let index = fixture.index()
        // Found only by another form of the word: a Mac without Russian word forms (GitHub's) finds nothing.
        let russianForms = MeetingSearchTests.russianLemmas ? ["бюджет", "\"бюджет запуска\"", "сталь", "стать"] : []
        for query in ["launch", "ёлка", "встреча", "meeting", "mark", "из-за", "ci/cd", "e-mail", "cafe", "5.14", "depl*", "launch budget"] + russianForms {
            let marks = SearchMarks(query)
            let hits = index.search(query, options: .init(hitsPerMeeting: 9, snippetLength: 9_999)).results.flatMap(\.hits)
            #expect(!hits.isEmpty, "\(query)")
            for hit in hits {
                let found = marks.ranges(in: hit.snippet).map { (hit.snippet as NSString).substring(with: NSRange($0)) }
                let characters = Array(hit.snippet)
                for match in hit.matches { #expect(found.contains { $0.contains(String(characters[match])) }, "\(query): \(hit.snippet)") }
            }
        }
    }
}
