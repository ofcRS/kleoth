import Foundation
import Testing
@testable import KleothCore

/// What the rating row shows between redraws (design §11, second review):
/// read once per cover off the main actor, never the state of another cover,
/// and never emptied while a fresh read is on its way.
@Suite struct CoverRatingCacheTests {
    private let first = CoverRecord(state: .drawn, style: "one-set", createdAt: "2026-12-01T11:00:00Z")
    private let second = CoverRecord(state: .drawn, style: "film-poster", createdAt: "2026-12-02T11:00:00Z")
    private var rated: CoverRating {
        var rating = CoverRating(of: first)
        rating.stars = 4
        return rating
    }

    @Test func theFirstAskReadsOnceAndThenAnswersFromMemory() throws {
        var cache = CoverRatingCache()
        let (shown, read) = cache.show("m", cover: first.createdAt)
        #expect(shown == .none)
        let started = try #require(read)
        let v1 = cache.show("m", cover: first.createdAt)
        #expect(v1.read == nil)
        let v2 = cache.finish(started, state: .ask(first), cover: first.createdAt)
        #expect(v2)
        let v3 = cache.show("m", cover: first.createdAt)
        #expect(v3.state == .ask(first))
        let v4 = cache.show("m", cover: first.createdAt)
        #expect(v4.read == nil)
    }

    /// The app comes forward: the row keeps what it shows while it is read
    /// again, so a comment being typed keeps its field and focus.
    @Test func comingForwardKeepsTheStateUntilTheNewReadLands() throws {
        var cache = CoverRatingCache()
        let read = try #require(cache.show("m", cover: first.createdAt).read)
        cache.finish(read, state: .ask(first), cover: first.createdAt)
        cache.refreshAll()
        let (shown, again) = cache.show("m", cover: first.createdAt)
        #expect(shown == .ask(first))
        let fresh = try #require(again)
        let v5 = cache.show("m", cover: first.createdAt)
        #expect(v5.state == .ask(first) && v5.read == nil)
        let v6 = cache.finish(fresh, state: .rated(first, rated), cover: first.createdAt)
        #expect(v6)
        let v7 = cache.show("m", cover: first.createdAt)
        #expect(v7.state == .rated(first, rated))
    }

    /// A read started before the app changed the cover lands late: it is
    /// thrown away, never shown as the new cover's.
    @Test func aReadFromBeforeAChangeIsThrownAway() throws {
        var cache = CoverRatingCache()
        let late = try #require(cache.show("m", cover: first.createdAt).read)
        cache.invalidate("m")
        let v8 = cache.finish(late, state: .ask(first), cover: first.createdAt)
        #expect(!v8)
        let (shown, read) = cache.show("m", cover: second.createdAt)
        #expect(shown == .none)
        let fresh = try #require(read)
        let v9 = cache.finish(fresh, state: .ask(second), cover: second.createdAt)
        #expect(v9)
        let v10 = cache.show("m", cover: second.createdAt)
        #expect(v10.state == .ask(second))
    }

    /// A cover drawn outside the app (`kleoth illustrate`) while the page is
    /// open: the old cover's question is never shown under the new picture.
    @Test func aCoverChangedOutsideIsNotAskedAboutAsTheOldOne() throws {
        var cache = CoverRatingCache()
        let read = try #require(cache.show("m", cover: first.createdAt).read)
        cache.finish(read, state: .ask(first), cover: first.createdAt)
        let (shown, again) = cache.show("m", cover: second.createdAt)
        #expect(shown == .none)
        let fresh = try #require(again)
        let v11 = cache.finish(fresh, state: .ask(second), cover: second.createdAt)
        #expect(v11)
        let v12 = cache.show("m", cover: second.createdAt)
        #expect(v12.state == .ask(second))
        // A read that saw the old file while the new one was written: read again.
        var other = CoverRatingCache()
        let stale = try #require(other.show("n", cover: first.createdAt).read)
        let v13 = other.finish(stale, state: .ask(first), cover: first.createdAt)
        #expect(v13)
        let v14 = other.show("n", cover: second.createdAt)
        #expect(v14.state == .none && v14.read == CoverRatingCache.Read(path: "n", generation: 1))
    }

    /// A cover with nothing to rate (an older look, a dropped-in picture) is
    /// read once, not on every redraw.
    @Test func nothingToRateIsReadOnce() throws {
        var cache = CoverRatingCache()
        let read = try #require(cache.show("m", cover: "2025-01-01T00:00:00Z").read)
        cache.finish(read, state: .none, cover: "2025-01-01T00:00:00Z")
        let v15 = cache.show("m", cover: "2025-01-01T00:00:00Z")
        #expect(v15.state == .none && v15.read == nil)
        let none = try #require(cache.show("n", cover: nil).read)
        cache.finish(none, state: .none, cover: nil)
        let v16 = cache.show("n", cover: nil)
        #expect(v16.state == .none && v16.read == nil)
    }

    /// A save shows at once, for the cover it was given to only, and a read
    /// that was on its way is thrown away.
    @Test func aSaveShowsAtOnceForItsCoverOnly() throws {
        var cache = CoverRatingCache()
        let read = try #require(cache.show("m", cover: first.createdAt).read)
        cache.finish(read, state: .ask(first), cover: first.createdAt)
        cache.refreshAll()
        let late = try #require(cache.show("m", cover: first.createdAt).read)
        cache.saved("m", state: .rated(first, rated))
        let v17 = cache.show("m", cover: first.createdAt)
        #expect(v17.state == .rated(first, rated) && v17.read == nil)
        let v18 = cache.finish(late, state: .ask(first), cover: first.createdAt)
        #expect(!v18)
        let v19 = cache.show("m", cover: first.createdAt)
        #expect(v19.state == .rated(first, rated))

        var moved = CoverRatingCache()
        let fresh = try #require(moved.show("m", cover: second.createdAt).read)
        moved.finish(fresh, state: .ask(second), cover: second.createdAt)
        moved.saved("m", state: .rated(first, rated))
        let v20 = moved.show("m", cover: second.createdAt)
        #expect(v20.state == .ask(second))
    }

    /// A removed cover or a deleted meeting: read afresh at the next ask.
    @Test func aDroppedMeetingIsReadAgain() throws {
        var cache = CoverRatingCache()
        let read = try #require(cache.show("m", cover: first.createdAt).read)
        cache.finish(read, state: .ask(first), cover: first.createdAt)
        cache.invalidate("m")
        let (shown, again) = cache.show("m", cover: first.createdAt)
        #expect(shown == .none)
        #expect(again != nil)
    }
}
