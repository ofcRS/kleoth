import Testing
@testable import KleothCore

@Suite struct MeetingSelectionTests {
    private func opened(_ all: [String] = ["c", "b", "a"]) -> MeetingSelection {
        var selection = MeetingSelection()
        selection.reload(all: all, shown: all)
        return selection
    }

    @Test func theNewestAtFirst() {
        #expect(opened().ids == ["c"])
        #expect(opened([]).ids.isEmpty)
    }

    @Test func theFirstMeetingOfAll() {
        var selection = opened([])
        selection.reload(all: ["a"], shown: ["a"])
        #expect(selection.ids == ["a"])
    }

    @Test func afterAReload() {
        var selection = opened()
        selection.pick(["a", "b"], shown: ["c", "b", "a"])
        selection.reload(all: ["d", "c", "b", "a"], shown: ["d", "c", "b", "a"])
        #expect(selection.ids == ["a", "b"])
        selection.reload(all: ["d", "c", "a"], shown: ["d", "c", "a"])
        #expect(selection.ids == ["a"])
        selection.reload(all: ["d", "c"], shown: ["d", "c"])
        #expect(selection.ids == ["d"])
    }

    @Test func clearedByHand() {
        var selection = opened()
        selection.pick([], shown: ["c", "b", "a"])
        #expect(selection.ids.isEmpty)
        selection.reload(all: ["d", "c"], shown: ["d", "c"])
        #expect(selection.ids.isEmpty)
        selection.enter(shown: ["c"])
        #expect(selection.ids == ["c"])
    }

    @Test func aHiddenRowStaysOpen() {
        var selection = MeetingSelection()
        selection.open("a")
        // The List writes an empty selection when the row goes.
        selection.pick([], shown: ["c"])
        #expect(selection.ids == ["a"])
        // Transcribed, so it left the section.
        selection.reload(all: ["c", "a"], shown: ["c"])
        #expect(selection.ids == ["a"])
        selection.enter(shown: ["c", "b"])
        #expect(selection.ids == ["c"])
    }

    @Test func aLinkBeforeTheListWasRead() {
        var selection = MeetingSelection()
        selection.open("b")
        selection.reload(all: ["c", "b"], shown: ["c", "b"])
        #expect(selection.ids == ["b"])
    }

    @Test func theLastShownOneIsGone() {
        // Deleted while nothing else is shown: the newest of all, not an empty page.
        var selection = opened()
        selection.open("a")
        selection.reload(all: ["c", "b"], shown: [])
        #expect(selection.ids == ["c"])
    }

    @Test func enteringASection() {
        var selection = opened()
        selection.pick(["a", "b"], shown: ["c", "b", "a"])
        selection.enter(shown: ["b"])
        #expect(selection.ids == ["b"])
        // Nothing in it, or not known yet: the open meeting stays.
        selection.enter(shown: [])
        #expect(selection.ids == ["b"])
    }

    @Test func aNewPickReplacesAHiddenOne() {
        var selection = MeetingSelection()
        selection.open("a")
        selection.pick(["c"], shown: ["c", "b"])
        #expect(selection.ids == ["c"])
    }
}
