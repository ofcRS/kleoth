import CoreGraphics
import Testing
@testable import KleothCore

/// A page as AppKit scrolls it: a document that gets shorter cuts the offset at once and tells so before the page's own
/// views are placed.
private struct Scrolled {
    var offset: CGFloat = 0
    var width: CGFloat = 792
    var visible: CGFloat = 760
    var head: CoverPlace.Head = .picture(aspect: 16.0 / 9)
    /// Under the picture. Nil: a short page, as high as it has to be to rest.
    var parts: CGFloat?
    var title: CGFloat = 0
    var keeper = CoverPageOffset()
    var corrections = 0

    var place: CoverPlace { CoverPlace(width: width, head: head) }
    var textY: CGFloat { place.height + 72 + title }
    var end: CGFloat { max(0, pageHeight - visible) }
    var pageHeight: CGFloat { place.height + max(visible - place.band, (parts ?? 0) + title) }
    var shape: CoverPageOffset.Shape { .init(width: width, visible: visible, page: pageHeight, head: head) }

    init(parts: CGFloat? = nil, head: CoverPlace.Head = .picture(aspect: 16.0 / 9)) {
        self.parts = parts
        self.head = head
        settle()
        corrections = 0
    }

    mutating func settle() {
        guard let to = keeper.settle(at: offset, shape, text: textY) else { return }
        offset = to
        corrections += 1
    }

    /// The page is laid out anew: AppKit's cut first, then our markers.
    mutating func change(_ change: (inout Scrolled) -> Void) {
        let old = (shape, textY)
        change(&self)
        if offset > end {
            offset = end
            // The document has its new height, the markers their old width.
            var mixed = old.0
            mixed.page = pageHeight
            mixed.visible = visible
            keeper.moved(to: offset, mixed, text: old.1)
        }
        settle()
    }

    mutating func scroll(to offset: CGFloat) {
        self.offset = min(offset, end)
        keeper.moved(to: self.offset, shape, text: textY)
    }
}

@Suite struct CoverPageOffsetTests {
    @Test func aPageOpensAtRest() {
        #expect(Scrolled().offset == 256)
        #expect(Scrolled(parts: 40_000).offset == 256)
        #expect(Scrolled(parts: 40_000, head: .none).offset == 0)
    }

    @Test func aShortPageStaysAtRestWhenItGetsNarrower() {
        var page = Scrolled()
        page.change { $0.width = 552 }
        #expect(page.offset == 121)
        page.change { $0.width = 792 }
        #expect(page.offset == 256)
        for width in stride(from: 792.0, through: 452, by: -20) { page.change { $0.width = width } }
        #expect(page.offset == page.place.rest)
        for width in stride(from: 452.0, through: 792, by: 20) { page.change { $0.width = width } }
        #expect(page.offset == 256)
    }

    @Test func aLowerWindowMovesNothing() {
        var page = Scrolled()
        for visible in [740.0, 600, 960, 760] {
            page.change { $0.visible = visible }
            #expect(page.offset == 256)
        }
    }

    /// The clip gets its new height before the page does.
    @Test(arguments: [256, 128] as [CGFloat])
    func aHigherWindowMovesNothing(offset: CGFloat) {
        var page = Scrolled()
        page.scroll(to: offset)
        for visible in [900.0, 960] {
            let old = page.pageHeight
            page.visible = visible
            page.offset = min(page.offset, old - visible)
            var early = page.shape
            early.page = old
            page.keeper.moved(to: page.offset, early, text: page.textY)
            if let to = page.keeper.settle(at: page.offset, early, text: page.textY) { page.offset = to }
            page.settle()
            #expect(page.offset == offset)
        }
    }

    @Test func theEndIsLeftAndFoundAgain() {
        var page = Scrolled(parts: 45_000)
        page.scroll(to: .greatestFiniteMagnitude)
        let was = page.offset
        page.change { $0.width = 1_032; $0.parts = 40_000 }
        #expect(page.offset == page.end && page.offset < was)
        page.change { $0.width = 792; $0.parts = 45_000 }
        #expect(page.offset == was)
    }

    @Test func aPageThatGrowsAfterACutStaysPut() {
        var page = Scrolled(parts: 10_000)
        page.scroll(to: .greatestFiniteMagnitude)
        page.change { $0.width = 1_032; $0.parts = 8_000 }
        let cut = page.offset
        page.corrections = 0
        page.change { $0.parts = 20_000 }
        #expect(page.offset == cut && page.corrections == 0)
        page.change { $0.parts = 30_000 }
        #expect(page.offset == cut)
    }

    @Test func aPageThatGetsShorterEndsWhereItEnds() {
        var page = Scrolled(parts: 40_000)
        page.scroll(to: 20_000)
        page.change { $0.parts = 2_000 }
        let end = page.end
        #expect(page.offset == end)
        page.change { $0.parts = 40_000 }
        #expect(page.offset == end)
    }

    @Test func theReaderIsNotCorrected() {
        var page = Scrolled(parts: 1_000)
        for height in stride(from: 2_000.0, through: 40_000, by: 1_250) {
            page.scroll(to: page.offset + 90)
            page.change { $0.parts = height }
        }
        #expect(page.corrections == 0)
    }

    @Test func aCoverThatArrivesLeavesTheTextWhereItIs() {
        for start in [60, 6_000] as [CGFloat] {
            var page = Scrolled(parts: 40_000, head: .none)
            page.scroll(to: start)
            let text = page.textY - page.offset
            page.change { $0.head = .picture(aspect: 16.0 / 9) }
            #expect(page.textY - page.offset == text)
            page.change { $0.head = .picture(aspect: 1) }
            #expect(page.textY - page.offset == text)
            page.change { $0.title = 26 }
            #expect(page.textY - page.offset == text)
            page.change { $0.head = .none; $0.title = 0 }
            #expect(page.offset == start)
        }
    }

    @Test func aCoverAfterARemovedOneOpensAtRest() {
        for start in [300, 100, 256] as [CGFloat] {
            var page = Scrolled(parts: 40_000)
            page.scroll(to: start)
            page.change { $0.head = .none }
            #expect(page.offset == 0)
            page.change { $0.head = .picture(aspect: 16.0 / 9) }
            #expect(page.offset == 256)
        }
    }

    @Test func pulledPastTheTopIsLeftAlone() {
        for head in [CoverPlace.Head.none, .picture(aspect: 16.0 / 9)] {
            var page = Scrolled(parts: 2_000, head: head)
            page.offset = -40
            page.keeper.moved(to: -40, page.shape, text: page.textY)
            page.corrections = 0
            page.change { $0.parts = 4_000 }
            #expect(page.offset == -40 && page.corrections == 0)
        }
    }

    @Test func pulledPastTheEndIsLeftAlone() {
        var page = Scrolled(parts: 2_000)
        page.offset = page.end + 30
        page.keeper.moved(to: page.offset, page.shape, text: page.textY)
        page.corrections = 0
        page.settle()
        #expect(page.corrections == 0)
    }

    /// AppKit puts the page on whole pixels a moment after we placed it.
    @Test func aRoundingIsNoScrolling() {
        var page = Scrolled(parts: 40_000)
        page.scroll(to: 100.3)
        page.change { $0.width = 612 }
        let place = page.offset
        page.keeper.moved(to: place + 0.25, page.shape, text: page.textY)
        page.offset = place + 0.25
        page.change { $0.width = 792 }
        #expect(page.offset == 100.3)
    }

    /// Another shape, the same height: nothing on the page gets another size, so nothing tells that it was laid out.
    @Test func afterANewCoverOfTheSameHeightTheReaderScrolls() {
        var page = Scrolled(parts: 40_000)
        page.scroll(to: 4_000)
        page.head = .picture(aspect: 1_365.0 / 768)
        #expect(page.place.height == 446)
        page.scroll(to: 4_600)
        page.change { $0.title = 40 }
        #expect(page.offset == 4_640)
    }
}
