import Foundation
import Testing
@testable import KleothCore

@Suite struct PageFindTests {
    private static let transcript = Transcript(utterances: [
        turn("speaker_0", "You", 0, "Good morning"),
        turn("speaker_1", "Ines", 12.344, "The lens comes in spring"),
        turn("speaker_0", "You", 12.344, "A lens, a lens and the budget"),
        turn("speaker_1", "Ines", 60, "Nothing new"),
        turn("speaker_1", "Ines", 61.2, "the lens costs more than the budget"),
        turn("speaker_2", nil, nil, "one more lens"),
    ])
    private static func turn(_ id: String, _ name: String?, _ start: Double?, _ text: String) -> Utterance {
        Utterance(speakerId: id, speakerName: name, start: start, text: text)
    }
    private static let summary = MeetingSummary(
        title: nil, tldr: " The lens came late. ", overview: "First about the harbour.\n\nThen the lens.\nThe lens is old.",
        actionItems: [
            .init(owner: "", task: " "), .init(owner: "Wren Example", task: "Call the harbour", due: "Friday"),
            .init(owner: "Ines", task: "Order the lens", due: "2026-01-30"), .init(owner: "Ines", task: "Order the lamp", due: nil),
        ],
        perSpeakerHighlights: [.init(speaker: "Ines", highlights: ["Knows the yard", "Asked for a lens"])])

    private func parts(_ transcript: Transcript? = transcript, summary: MeetingSummary? = summary) -> [PageFind.Part] {
        PageFind.parts(
            title: "Lens and light", summary: summary, checks: [.init(id: 4, seconds: 9, say: "The lens is in stock", detail: "Two lenses.")],
            transcript: transcript, userNames: ["wren example"])
    }
    private func find(_ query: String, _ start: PageFind.Start = .first(fromTurn: nil), _ parts: [PageFind.Part]? = nil) -> PageFind {
        PageFind(parts ?? self.parts(), marks: SearchMarks(query), start: start)
    }
    private func places(_ find: PageFind) -> [PageFind.Place] { find.matches.map(\.place) }
    private func opened(_ query: String, _ hit: PageFind.Hit, _ parts: [PageFind.Part]? = nil) -> PageFind.Place? {
        let find = find(query, .hit(hit), parts)
        return find.currentMatch?.place ?? find.opened
    }

    // MARK: The page

    @Test func inThePagesOrder() {
        #expect(places(find("lens")) == [
            .title, .summary, .task(1), .say(0), .detail(0), .overview, .overview, .said(person: 0, line: 1), .turn(1), .turn(2), .turn(2), .turn(4), .turn(5),
        ])
        #expect(find("lens").current == 0)
        #expect(find("zeppelin").matches.isEmpty && find("zeppelin").current == nil)
        #expect(find("  ").current == nil)
    }

    @Test func nextGoesAroundAtBothEnds() {
        var find = find("lens")
        find.step(-1)
        #expect(find.current == 12)
        find.step(1)
        find.step(1)
        #expect(find.current == 1)
        var none = self.find("zeppelin")
        none.step(1)
        #expect(none.current == nil)
    }

    @Test func marksAreForTheTextThatWasSearched() {
        var find = find("lens")
        for _ in 0..<9 { find.step(1) }
        let text = Self.transcript.utterances[2].text
        #expect(find.marks(at: .turn(2), in: text) == [.init(range: 2..<6, isCurrent: true), .init(range: 10..<14, isCurrent: false)])
        #expect(find.marks(at: .turn(2), in: "another text").isEmpty)
        #expect(find.turns.keys.sorted() == [1, 2, 4, 5] && find.turns[2]?.first?.isCurrent == true)
    }

    @Test func theFirstMatchFromATurnOn() {
        #expect(find("lens", .first(fromTurn: 3)).currentMatch?.place == .turn(4))
        // Nothing further down: from the top again.
        #expect(find("budget", .first(fromTurn: 5)).currentMatch?.place == .turn(2))
    }

    @Test func aPageReadAgainKeepsTheCurrentMatch() {
        var before = find("lens")
        for _ in 0..<11 { before.step(1) }
        #expect(before.currentMatch?.place == .turn(4))
        var longer = Self.summary
        longer.tldr = "The lens, the lens."
        #expect(find("lens", .keep(before.currentMatch), parts(summary: longer)).currentMatch == before.currentMatch)
        // Its turn has other words now: the next one.
        var other = Self.transcript
        other.utterances[4].text = "it costs more"
        #expect(find("lens", .keep(before.currentMatch), parts(other)).currentMatch?.place == .turn(5))
        // The transcript comes later than the rest.
        let early = find("lens", .first(fromTurn: nil), parts(nil))
        #expect(find("lens", .keep(early.currentMatch)).current == 0)
        #expect(find("lens", .keep(nil)).current == 0)
    }

    // MARK: Which turn

    @Test func aHitOpensAtItsTurn() {
        // The index has 12.34 for 12.344.
        #expect(opened("lens", .init(kind: .transcript, speaker: "Ines", start: 12.34, words: "The lens comes in spring")) == .turn(1))
        #expect(opened("lens", .init(kind: .transcript, speaker: "You", start: 12.34, words: "A lens, a lens…")) == .turn(2))
        #expect(opened("lens", .init(kind: .transcript, speaker: "Ines", start: 61.2, words: "…lens costs more…")) == .turn(4))
        // No time: that speaker's first with these words.
        #expect(opened("lens", .init(kind: .transcript, speaker: "speaker_2", words: "one more lens")) == .turn(5))
        #expect(opened("lens", .init(kind: .transcript, speaker: "Ines", words: "gone")) == .turn(1))
        // Renamed since: the time alone, and of two at one time the words tell.
        #expect(opened("lens", .init(kind: .transcript, speaker: "Mara", start: 12.34, words: "A lens, a lens and the budget")) == .turn(2))
        // The turn at 60 has no match, the one a moment later has.
        #expect(opened("lens", .init(kind: .transcript, speaker: "Ines", start: 60, words: "gone")) == .turn(4))
    }

    @Test func aHitInACutRowIsItsOwnMatch() {
        let find = find("lens", .hit(.init(kind: .transcript, speaker: "You", start: 12.34, words: "…a lens and the budget")))
        #expect(find.currentMatch == .init(place: .turn(2), range: 10..<14))
    }

    @Test func transcribedAgainSince() {
        let without = Transcript(utterances: [Self.turn("speaker_0", nil, 3, "nothing")])
        // Another match of the page, or none.
        #expect(opened("lens", .init(kind: .transcript, start: 3, words: "lens"), parts(without)) == .title)
        #expect(opened("budget", .init(kind: .transcript, start: 3, words: "budget"), parts(without)) == nil)
    }

    // MARK: Tasks and the rest

    /// The index has "owner: task (due …)" in one row.
    @Test func aTaskOpensAtThatTask() {
        #expect(opened("lens", .init(kind: .actionItem, speaker: "Ines", words: "Ines: Order the lens (due 2026-01-30)")) == .task(1))
        #expect(opened("lamp", .init(kind: .actionItem, words: "Ines: Order the lamp")) == .task(2))
        let ines = find("ines", .hit(.init(kind: .actionItem, words: "Ines: Order the lamp")))
        #expect(ines.currentMatch == .init(place: .owner(2), range: 0..<4))
        // The page says "You".
        let you = find("wren", .hit(.init(kind: .actionItem, words: "Wren Example: Call the harbour (due Friday)")))
        #expect(you.currentMatch == .init(place: .owner(0), range: 0..<3))
        #expect(opened("friday", .init(kind: .actionItem, words: "Wren Example: Call the harbour (due Friday)")) == .due(0))
        // A word of the index's own: at the task, with nothing marked.
        let due = find("due", .hit(.init(kind: .actionItem, words: "…Order the lens (due 2026-01-30)")))
        #expect(due.currentMatch == nil && due.opened == .task(1))
    }

    @Test func linesAndParagraphs() {
        #expect(opened("lens", .init(kind: .highlight, speaker: "Ines", words: "Asked for a lens")) == .said(person: 0, line: 1))
        // The second paragraph of two lines, each a row of the index.
        let find = find("lens", .hit(.init(kind: .overview, words: "The lens is old.")))
        #expect(find.currentMatch.map { ($0.place == .overview) && $0.range.lowerBound > 40 } == true)
        #expect(opened("lens", .init(kind: .tldr, words: "The lens came late.")) == .summary)
    }

    // MARK: Drawing

    @Test func theWantedBlockComesFirst() {
        let blocks = TranscriptBlocks(turns: 130)   // six
        #expect(blocks.order(first: 80, drawn: []) == [3, 4, 2, 0, 1, 5])
        #expect(blocks.order(first: 0, drawn: []) == [0, 1, 2, 3, 4, 5])
        #expect(blocks.order(first: 129, drawn: [0, 1]) == [5, 4, 2, 3])
        #expect(blocks.order(first: 900, drawn: []).first == 5)
        #expect(TranscriptBlocks(turns: 0).order(first: 3, drawn: []).isEmpty)
    }

    @Test func marksComeNearestFirst() {
        let blocks = TranscriptBlocks(turns: 500)
        #expect(blocks.marking([0, 2, 5, 6, 7, 9, 19], around: 150) == [[6], [5, 7, 9, 2], [0, 19]])
        #expect(blocks.marking([1, 2], around: nil) == [[1, 2]])
        #expect(blocks.marking([], around: 4).isEmpty)
    }

    @Test func whichTurnIsAtTheTop() {
        let turns = (0..<100).map { _ in Self.turn("a", nil, nil, String(repeating: "x", count: 50)) }
        #expect(PageFind.turn(at: 0.5, of: turns) == 50)
        #expect(PageFind.turn(at: 0, of: turns) == nil && PageFind.turn(at: 1.2, of: turns) == 99 && PageFind.turn(at: 0.5, of: []) == nil)
    }
}
