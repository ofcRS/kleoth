import CoreGraphics
import Testing
@testable import KleothCore

@Suite struct WindowColumnsTests {
    @Test(arguments: [(760, false), (999, false), (999.9, false), (1_000, true), (1_440, true)] as [(CGFloat, Bool)])
    func sidebarNeedsRoom(width: CGFloat, shows: Bool) {
        #expect(WindowColumns(window: width, isHiddenByUser: false).showsSidebar == shows)
        #expect(!WindowColumns(window: width, isHiddenByUser: true).showsSidebar)
    }

    @Test func itComesAndGoesWithTheWidth() {
        var columns = WindowColumns(window: 1_180, isHiddenByUser: false)
        columns.resized(to: 990)
        #expect(!columns.showsSidebar && !columns.isHiddenByUser)
        columns.resized(to: 1_000)
        #expect(columns.showsSidebar)
    }

    @Test func hiddenByTheUserStaysHidden() {
        var columns = WindowColumns(window: 1_180, isHiddenByUser: false)
        #expect(columns.set(sidebar: false) == nil)
        #expect(!columns.showsSidebar && columns.isHiddenByUser)
        columns.resized(to: 800); columns.resized(to: 1_600)
        #expect(!columns.showsSidebar)
        #expect(columns.set(sidebar: true) == nil)
        #expect(columns.showsSidebar && !columns.isHiddenByUser)
    }

    @Test func openedInANarrowWindow() {
        var columns = WindowColumns(window: 860, isHiddenByUser: false)
        #expect(columns.set(sidebar: true) == 1_000 && columns.showsSidebar)
        // It could not grow: stays open until it is hidden.
        columns.resized(to: 860)
        #expect(columns.showsSidebar)
        #expect(columns.set(sidebar: false) == nil && !columns.showsSidebar && !columns.isHiddenByUser)
        // It grew: from now on the width decides again.
        #expect(columns.set(sidebar: true) == 1_000)
        columns.resized(to: 1_000); columns.resized(to: 980)
        #expect(!columns.showsSidebar)
    }

    @Test func hiddenByTheUserThenOpenedNarrow() {
        var columns = WindowColumns(window: 860, isHiddenByUser: true)
        #expect(columns.set(sidebar: true) == 1_000)
        #expect(!columns.isHiddenByUser)
    }

    @Test(arguments: [(1_180, 304, 304), (1_000, 420, 329), (1_091, 420, 420), (760, 420, 319), (1_180, 100, 260), (1_180, 900, 420),
                      (1_180, .nan, 304)] as [(CGFloat, CGFloat, CGFloat)])
    func listLeavesThePageItsRoom(window: CGFloat, wanted: CGFloat, width: CGFloat) {
        #expect(WindowColumns(window: window, isHiddenByUser: false).list(wanted: wanted) == width)
    }

    @Test func theListIsNeverTooNarrow() {
        // Opened where the window can't grow: the page is cut, not the list.
        var columns = WindowColumns(window: 760, isHiddenByUser: false)
        _ = columns.set(sidebar: true)
        columns.resized(to: 760)
        #expect(columns.list(wanted: 304) == 260)
    }

    private let screen = CGRect(x: 0, y: 30, width: 1_440, height: 840)

    @Test func widerStaysOnTheScreen() {
        func wider(_ x: CGFloat, _ width: CGFloat, to new: CGFloat) -> CGRect {
            WindowColumns.frame(CGRect(x: x, y: 50, width: width, height: 600), width: new, screen: screen)
        }
        #expect(wider(100, 800, to: 1_000) == CGRect(x: 100, y: 50, width: 1_000, height: 600))
        #expect(wider(600, 800, to: 1_000) == CGRect(x: 440, y: 50, width: 1_000, height: 600))
        #expect(wider(600, 800, to: 2_000) == CGRect(x: 0, y: 50, width: 1_440, height: 600))
        // Hanging over the left edge: only as far to the left as it was.
        #expect(wider(-40, 800, to: 1_000).minX == -40)
    }

    @Test func theFirstOpeningAfterTheUpdate() {
        let old = CGRect(x: 240, y: 100, width: 960, height: 640)
        #expect(WindowColumns.firstFrame(old, screen: screen, wasWidened: false) == CGRect(x: 240, y: 100, width: 1_180, height: 640))
        #expect(WindowColumns.firstFrame(old, screen: screen, wasWidened: true) == nil)
        #expect(WindowColumns.firstFrame(CGRect(x: 0, y: 30, width: 1_300, height: 700), screen: screen, wasWidened: false) == nil)
        // A small screen: as wide as it is.
        let small = CGRect(x: 0, y: 0, width: 1_024, height: 700)
        #expect(WindowColumns.firstFrame(old, screen: small, wasWidened: false) == CGRect(x: 0, y: 100, width: 1_024, height: 640))
    }

    @Test func sections() {
        #expect(WindowSection.meetings.listsMeetings && WindowSection.notTranscribed.listsMeetings && WindowSection.repeating("s").listsMeetings)
        #expect(!WindowSection.dictations.listsMeetings && !WindowSection.screenRecordings.listsMeetings)
    }
}
