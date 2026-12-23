import Foundation
import Testing
@testable import KleothCore

/// What the page shows of the ticks while clicks and reads overtake each other.
@Suite struct MeetingTicksStateTests {
    private let draft = ActionItem(owner: "Wren", task: "Send the draft to Ines"), lamp = ActionItem(owner: "", task: "Order the lamp glass")
    private func done(_ items: ActionItem...) -> MeetingTicks { .done(Set(items.map(AfterMeetingReminders.itemKey))) }

    @Test func aClickShowsAtOnce() {
        var state = MeetingTicksState(done())
        let click = state.click(true, draft)
        #expect(click != nil && state.ticks == done(draft))
        let again = state.click(true, lamp)
        _ = state.click(false, draft)
        #expect(again != nil && state.ticks == done(lamp))
    }

    /// A page that is loading never undoes a tick.
    @Test func aReadFromBeforeTheClickIsDropped() {
        var state = MeetingTicksState(done())
        let read = state.now
        _ = state.click(true, draft)
        state.apply(done(), asOf: read)
        #expect(state.ticks == done(draft))
        // One that began after it counts: the file may have changed.
        state.apply(done(draft, lamp), asOf: state.now)
        #expect(state.ticks == done(draft, lamp))
    }

    @Test func aTickThatWasNotSavedGoesBack() throws {
        var state = MeetingTicksState(done(lamp))
        let clicked = state.click(true, draft)
        let click = try #require(clicked)
        state.saved(done(lamp), click: click, problem: "The disk is full.")
        #expect(state.ticks == done(lamp) && state.problem == "The disk is full.")
        // The next click is a new try.
        let clickedAgain = state.click(true, draft)
        let next = try #require(clickedAgain)
        #expect(state.problem == nil && state.ticks == done(lamp, draft))
        state.saved(done(lamp, draft), click: next, problem: nil)
        #expect(state.problem == nil && state.ticks == done(lamp, draft))
    }

    /// The first of two quick clicks fails: the second stays, and the last word is the file's.
    @Test func aLaterClickOutlivesAnEarlierFailure() throws {
        var state = MeetingTicksState(done())
        let one = state.click(true, draft), two = state.click(true, lamp)
        let first = try #require(one), second = try #require(two)
        state.saved(done(), click: first, problem: "The disk is full.")
        #expect(state.ticks == done(draft, lamp) && state.problem == "The disk is full.")
        state.saved(done(lamp), click: second, problem: nil)
        #expect(state.ticks == done(lamp) && state.problem == "The disk is full.")
    }

    @Test func ticksThatCannotBeReadCannotBeClicked() {
        var state = MeetingTicksState(.unreadable)
        let click = state.click(true, draft)
        #expect(click == nil && state.ticks == .unreadable)
        state.apply(done(lamp), asOf: state.now)
        #expect(state.ticks == done(lamp))
    }
}

@Suite struct TranscriptBlocksTests {
    @Test func everyTurnIsInOneBlock() {
        for turns in [0, 1, 24, 25, 26, 800] {
            let blocks = TranscriptBlocks(turns: turns)
            #expect((0..<blocks.count).flatMap { Array(blocks.turns(in: $0)) } == Array(0..<turns), "\(turns)")
            #expect((0..<blocks.count).allSatisfy { blocks.turns(in: $0).count <= 25 && !blocks.turns(in: $0).isEmpty })
        }
        #expect(TranscriptBlocks(turns: 800).count == 32)
    }

    @Test func blocksNeededForATurn() {
        // One more than its own, so there is something under it to scroll by, unless it is the last.
        #expect([0, 24, 25, 49, 50, 59].map(TranscriptBlocks(turns: 60).needed(toShow:)) == [2, 2, 3, 3, 3, 3])
        #expect(TranscriptBlocks(turns: 3).needed(toShow: 0) == 1)
    }
}
