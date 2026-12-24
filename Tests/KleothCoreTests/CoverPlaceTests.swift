import CoreGraphics
import Testing
@testable import KleothCore

private let wide: CGFloat = 16.0 / 9

private func page(_ width: CGFloat, _ aspect: CGFloat = wide) -> CoverPlace {
    CoverPlace(width: width, head: .picture(aspect: aspect))
}

private func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

/// The meeting page's cover: how high it is, where the page rests, and what stays where when the page changes. An offset
/// of 0 shows the whole picture.
@Suite struct CoverPlaceTests {
    @Test(arguments: [
        (832.0, 16.0 / 9, 468.0, 278.0), (792, 16.0 / 9, 446, 256), (440, 16.0 / 9, 248, 58), (1_100, 16.0 / 9, 619, 429),
        (832, 1, 832, 642), (832, 0.75, 832, 642), (440, 4, 110, 0),
    ] as [(CGFloat, CGFloat, CGFloat, CGFloat)])
    func aPictureRestsWithItsBandAtTheTop(width: CGFloat, aspect: CGFloat, height: CGFloat, rest: CGFloat) {
        #expect(page(width, aspect).height == height)
        #expect(page(width, aspect).rest == rest)
        #expect(page(width, aspect).band == min(190, height))
    }

    @Test func anUnreadableFileHasABandAndNothingAbove() {
        let place = CoverPlace(width: 832, head: .unreadable)
        #expect(place.height == 190 && place.band == 190 && place.rest == 0)
    }

    @Test func withoutACoverThereIsRoomForTheToolbar() {
        let place = CoverPlace(width: 832, head: .none)
        #expect(place.height == 52 && place.band == 52 && place.rest == 0)
    }

    // `CGFloat`: `#expect` calls a `Double` with the same number another value.
    @Test(arguments: [0, 70, 139, 278, 400, 468] as [CGFloat])
    func whatIsSeenIsTheMiddleOfThePicture(offset: CGFloat) {
        let below = page(832).pictureMove(at: offset, reduceMotion: false)   // cut at the bottom
        #expect(offset - below == below)                                    // cut at the top
    }

    // MARK: The page changes

    @Test func aCoverThatArrivesLeavesTheTextWhereItIs() {
        let before = CoverPlace(width: 832, head: .none)
        #expect(page(832).offset(keeping: before.place(at: 60), from: 60, textMoved: 392) == 452)
        #expect(page(832).offset(keeping: before.place(at: 3), from: 3, textMoved: 392) == 278)
    }

    @Test func aWidthChangeKeepsTheShareAboveRest() {
        let half = page(832).place(at: 139)
        #expect(close(page(1_100).offset(keeping: half, from: 139, textMoved: 151), 214.5))
        #expect(close(page(832).offset(keeping: half, from: 214.5, textMoved: -151), 139))
        #expect(page(1_100).offset(keeping: page(832).place(at: 278), from: 278, textMoved: 151) == 429)
        #expect(page(1_100).offset(keeping: page(832).place(at: 0), from: 0, textMoved: 151) == 0)
    }

    @Test func belowRestTheTextStays() {
        let below = page(832).place(at: 3_000)
        #expect(below == .below)
        #expect(page(1_100).offset(keeping: below, from: 3_000, textMoved: 151) == 3_151)
        #expect(page(832).offset(keeping: below, from: 3_151, textMoved: -151) == 3_000)
    }

    @Test func aRemovedCoverGoesToTheTop() {
        let without = CoverPlace(width: 832, head: .none)
        for offset in [278, 100, 0] as [CGFloat] {
            #expect(without.offset(keeping: page(832).place(at: offset), from: offset, textMoved: -432) == 0)
        }
        #expect(without.offset(keeping: page(832).place(at: 452), from: 452, textMoved: -432) == 20)
        #expect(without.offset(keeping: page(832).place(at: 300), from: 300, textMoved: -432) == 0)
    }

    @Test func belowRestNeverEndsAboveIt() {
        #expect(page(832, 1).offset(keeping: page(832).place(at: 300), from: 300, textMoved: 0) == 642)
    }

    @Test func restHasATolerance() {
        #expect(page(832).place(at: 277.6) == .rest)
        #expect(page(832).place(at: 278.4) == .rest)
        #expect(page(832).place(at: 276) == .above(share: 276.0 / 278))
        let without = CoverPlace(width: 832, head: .none)
        #expect(without.place(at: 4) == .rest)
        #expect(without.place(at: 5) == .below)
    }

    // MARK: The bar

    @Test func theBarComesWhenLessThan52PointsAreLeft() {
        #expect(!page(832).showsBar(at: 416) && page(832).showsBar(at: 417))
        #expect(!CoverPlace(width: 832, head: .none).showsBar(at: 4) && CoverPlace(width: 832, head: .none).showsBar(at: 5))
        #expect(!CoverPlace(width: 832, head: .unreadable).showsBar(at: 138))
        #expect(CoverPlace(width: 832, head: .unreadable).showsBar(at: 139))
    }

    @Test func theBarLeavesRoomForTheButtons() {
        for (column, isHidden, width) in [(792.0, false, 560.0), (652, false, 462), (960, true, 560), (700, true, 360), (440, true, 50)] as [(CGFloat, Bool, CGFloat)] {
            #expect(CoverPlace.barWidth(column: column, isSidebarHidden: isHidden) == width)
        }
    }

    // MARK: Keys, motion

    @Test func homeAndPageUpStopAtRest() {
        #expect(page(832).stop(from: 9_000, wanted: 0) == 278)
        #expect(page(832).stop(from: 278, wanted: 0) == 0)
        #expect(page(832).stop(from: 200, wanted: 0) == 0)
        #expect(page(832).stop(from: 9_000, wanted: 8_380) == 8_380)
        #expect(page(832).stop(from: 300, wanted: -400) == 278)
        #expect(page(832).stop(from: 278, wanted: -400) == 0)
    }

    @Test func reduceMotionMovesNothing() {
        #expect(page(832).pictureMove(at: 100, reduceMotion: true) == 0)
        #expect(page(832).stretch(at: -60, reduceMotion: true) == 1)
        #expect(page(832).stillCopyOpacity(at: 400) == 1)
        #expect(page(832).stillCopyOpacity(at: 278) == 1)
        #expect(page(832).stillCopyOpacity(at: 258) == 0.5)
        #expect(page(832).stillCopyOpacity(at: 238) == 0)
        #expect(page(832).stillCopyOpacity(at: 0) == 0)
    }

    @Test func pulledPastTheTopItStretches() {
        #expect(close(page(832).stretch(at: -46.8, reduceMotion: false), 1.1))
        #expect(page(832).stretch(at: 0, reduceMotion: false) == 1)
        #expect(page(832).stretch(at: 50, reduceMotion: false) == 1)
        #expect(page(832).pictureMove(at: -46.8, reduceMotion: false) == 0)
    }

    @Test func brokenNumbers() {
        for place in [page(0), page(-5), page(832, 0), page(832, .nan), page(832, -1), page(.nan), page(832, .infinity)] {
            #expect(place.height.isFinite && place.height >= 0)
            #expect(place.rest.isFinite && place.rest >= 0)
            #expect(place.band <= place.height)
            #expect(place.place(at: .nan) == .rest)
            #expect(place.pictureMove(at: .nan, reduceMotion: false) == 0)
            #expect(place.stretch(at: .nan, reduceMotion: false) == 1)
            #expect(place.stretch(at: -10, reduceMotion: false).isFinite)
            #expect(place.stillCopyOpacity(at: .nan) == 1)
            #expect(place.offset(keeping: .below, from: .nan, textMoved: 0) == place.rest)
            #expect(place.stop(from: .nan, wanted: .nan).isFinite)
        }
    }
}
