import Foundation
import Testing
@testable import KleothCore

/// Several groups out of one pass over the index: what the find panel asks (redesign stage 7).
@Suite struct MeetingSearchGroupsTests {
    private static let said = MeetingSearchOptions(limit: 4, hitsPerMeeting: 2, kinds: [.transcript], needsEveryTerm: true)
    private static let written = MeetingSearchOptions(
        limit: 2, hitsPerMeeting: 1, kinds: Set(SearchRowKind.allCases).subtracting([.title, .transcript]), needsEveryTerm: true)

    private func library() throws -> LibraryFixture {
        let fixture = try LibraryFixture()
        try fixture.meeting(
            "meeting-2026-04-01-100000", title: "Harbour budget", startedAt: "2026-04-01T12:00:00Z", participants: ["Ines Example"],
            summary: LibraryFixture.summary(tldr: "The lens came late.", actionItems: [("Ines Example", "Order the lens", "Friday")]),
            turns: [
                .init(speaker: "speaker_0", start: 0, text: "the budget first"),
                .init(speaker: "speaker_1", start: 30, text: "the lens arrives in spring, the budget holds"),
                .init(speaker: "speaker_0", start: 65, text: "a budget is a budget"),
            ])
        try fixture.meeting(
            "meeting-2026-04-02-100000", title: "Weekly sync", startedAt: "2026-04-02T12:00:00Z",
            turns: [
                .init(speaker: "speaker_0", start: 0, text: "we talked about the budget for the migration"),
                .init(speaker: "speaker_1", start: 12, text: "the lighthouse lens"),
            ])
        try fixture.meeting(
            "meeting-2026-04-03-100000", title: "Lens and light", startedAt: "2026-04-03T12:00:00Z",
            turns: [.init(speaker: "speaker_0", start: 0, text: "nothing about it here")])
        return fixture
    }

    /// The numbers were written down before `kinds` came.
    @Test func withoutKindsEverythingIsAsBefore() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        func line(_ query: String) -> [String] {
            index.search(query).results.map { result in
                "\(result.id.dropFirst(16).prefix(2)) \(String(format: "%.6f", result.score)) \(result.matchedTerms.joined(separator: "+")) \(result.totalHits) "
                    + result.hits.map { "\($0.kind.rawValue)\($0.start.map { "@\(Int($0))" } ?? "")" }.joined(separator: ",")
            }
        }
        #expect(line("lens budget") == ["01 1.043714 lens+budget 6 u@30,t,u@0", "02 0.667817 lens+budget 2 u@0,u@12", "03 0.251591 lens 1 t"])
        #expect(line("\"the lens\"") == ["01 0.744836 the lens 3 s,a,u@30"])
        #expect(line("ines") == ["01 1.554365 ines 2 p,a"])
    }

    private func find(_ text: String, _ index: MeetingSearchIndex) -> (said: MeetingSearchResponse, written: MeetingSearchResponse, folders: Set<String>) {
        let found = index.search(text, groups: [Self.said, Self.written])!
        return (found.groups[0], found.groups[1], found.withEveryTerm)
    }
    private func day(_ id: String) -> String { String(id.dropFirst(16).prefix(2)) }

    @Test func aGroupHasOnlyItsKinds() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let found = find("lens", fixture.index())
        // The third has it in its title only.
        #expect(Set(found.said.results.map { day($0.id) }) == ["01", "02"])
        #expect(found.said.results.allSatisfy { $0.hits.allSatisfy { $0.kind == .transcript } })
        #expect(found.written.results.map { day($0.id) } == ["01"])
        #expect(found.written.results.first?.hits.map(\.kind) == [.tldr])
        #expect(Set(found.folders.map(day)) == ["01", "02", "03"])
    }

    @Test func theWordsMayStandInDifferentPlaces() throws {
        let fixture = try library()
        defer { fixture.remove() }
        // Ines is a guest and has a task, the migration was said in another meeting.
        let found = find("ines budget", fixture.index())
        #expect(found.said.results.map { day($0.id) } == ["01"])
        #expect(found.said.results.first?.matchedTerms == ["ines", "budget"])
        #expect(found.said.results.first?.hits.count == 2)
        #expect(found.folders.map(day) == ["01"])
        // Every word is needed.
        let none = find("ines migration", fixture.index())
        #expect(none.said.results.isEmpty && none.written.results.isEmpty && none.folders.isEmpty)
    }

    @Test func aPhraseHasToStandTogether() throws {
        let fixture = try library()
        defer { fixture.remove() }
        // Both words are in the second meeting, apart.
        #expect(find("\"lighthouse budget\"", fixture.index()).folders.isEmpty)
        #expect(find("\"lighthouse lens\"", fixture.index()).folders.map(day) == ["02"])
    }

    @Test func oneCallAnswersAsSeveral() throws {
        let fixture = try library()
        defer { fixture.remove() }
        let index = fixture.index()
        for query in ["lens", "budget", "ines budget", "\"the lens\"", "migr*", "nowhere", "  "] {
            let together = find(query, index)
            #expect(together.said.results == index.search(query, options: Self.said).results)
            #expect(together.written.results == index.search(query, options: Self.written).results)
        }
    }

    @Test func limitsAndHits() throws {
        let fixture = try library()
        defer { fixture.remove() }
        for number in 10..<20 {
            try fixture.meeting("meeting-2026-05-\(number)-100000", title: "Call \(number)", startedAt: "2026-05-\(number)T12:00:00Z",
                                turns: (0..<4).map { .init(speaker: "speaker_\($0 % 2)", start: Double($0), text: "the zeppelin again") })
        }
        let found = find("zeppelin", fixture.index())
        #expect(found.said.results.count == 4 && found.said.matchingMeetings == 10)
        #expect(found.said.results.map(\.totalHits) == [4, 4, 4, 4])
        #expect(found.said.results.map(\.hits.count) == [2, 2, 2, 2])
        // As often in each: the newest first.
        #expect(found.said.results.map(\.title) == ["Call 19", "Call 18", "Call 17", "Call 16"])
        #expect(found.folders.count == 10)
    }

    @Test func stoppedIsNoAnswer() throws {
        let fixture = try library()
        defer { fixture.remove() }
        #expect(fixture.index().search("lens", groups: [Self.said], shouldStop: { true }) == nil)
        #expect(fixture.index().search("  ", groups: [Self.said])?.groups.first?.results.isEmpty == true)
    }
}
