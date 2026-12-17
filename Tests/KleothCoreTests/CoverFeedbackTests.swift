import Foundation
import Testing
@testable import KleothCore

/// `cover-feedback.json` (covers looks and rating design §4.2): the owner's
/// stars and comments, one entry per cover, kept when the cover is redrawn.
@Suite struct CoverFeedbackTests {
    private let store = CoverFeedbackStore()

    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-cover-feedback-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("meeting-2026-12-01-100000", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func remove(_ dir: URL) { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

    private func url(_ dir: URL) -> URL { dir.appendingPathComponent("cover-feedback.json") }

    private func object(_ dir: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url(dir))) as? [String: Any])
    }

    private func record(_ createdAt: String, style: CoverStyle = .filmPoster) -> CoverRecord {
        CoverRecord(state: .drawn, style: style.rawValue, createdAt: createdAt, subject: "the lighthouse",
                    hero: "a striped lighthouse", look: "two-colour lithograph")
    }

    private func rating(_ createdAt: String, stars: Int?, liked: String? = nil, disliked: String? = nil) -> CoverRating {
        var rating = CoverRating(of: record(createdAt))
        rating.stars = stars
        rating.liked = liked
        rating.disliked = disliked
        rating.ratedAt = "2026-12-16T10:20:00Z"
        return rating
    }

    @Test func aRatingRoundTripsInSnakeCase() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        #expect(store.ratings(in: dir).isEmpty)
        let saved = rating("2026-12-16T10:15:00Z", stars: 2, liked: "the big shape", disliked: "too dark")
        try store.save(saved, in: dir)

        #expect(store.ratings(in: dir) == [saved])
        #expect(store.rating(of: record("2026-12-16T10:15:00Z"), in: dir) == saved)
        #expect(store.rating(of: record("2026-12-16T11:00:00Z"), in: dir) == nil)
        let file = try object(dir)
        #expect(file["version"] as? Int == 1)
        let entry = try #require((file["ratings"] as? [[String: Any]])?.first)
        #expect(Set(entry.keys) == [
            "cover_created_at", "style", "subject", "hero", "look", "stars", "liked", "disliked", "rated_at",
        ])
    }

    /// A redraw writes another cover's entry; the old picture's stays.
    @Test func everyCoverHasItsOwnEntry() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        let first = rating("2026-12-16T10:15:00Z", stars: 1, disliked: "too dark")
        let second = rating("2026-12-16T12:00:00Z", stars: 5)
        try store.save(first, in: dir)
        try store.save(second, in: dir)
        var edited = first
        edited.stars = 3
        edited.disliked = nil
        try store.save(edited, in: dir)
        #expect(store.ratings(in: dir) == [edited, second])
    }

    /// New Cover rewrites `cover.json` and replaces the picture; the rating is untouched.
    @Test func aRatingSurvivesNewCoverAndRemoveCover() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        let covers = CoverStore()
        let jpeg = CoverTestImages.png(width: 16, height: 9)
        let trash: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
        try covers.install(jpeg: jpeg, record: record("2026-12-16T10:15:00Z"), in: dir, trash: trash)
        let saved = rating("2026-12-16T10:15:00Z", stars: 2, disliked: "too dark")
        try store.save(saved, in: dir)
        try covers.install(jpeg: jpeg, record: record("2026-12-16T12:00:00Z", style: .oneSet), in: dir, trash: trash)
        #expect(store.ratings(in: dir) == [saved])
        try covers.remove(in: dir, now: Date(), trash: trash)
        #expect(store.ratings(in: dir) == [saved])
    }

    @Test func unknownFieldsAndUndecodableEntriesAreKept() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        let stored = """
        {"version": 7, "later": {"a": [1, 2.5]}, "ratings": [
          {"cover_created_at": "2026-12-16T10:15:00Z", "stars": 4, "mood": "sunny"},
          {"cover_created_at": 12, "stars": "many"},
          "a note"
        ]}
        """
        try Data(stored.utf8).write(to: url(dir))
        #expect(store.ratings(in: dir).map(\.stars) == [4])

        try store.save(rating("2026-12-16T10:15:00Z", stars: 5, liked: "bold"), in: dir)

        let file = try object(dir)
        #expect(file["version"] as? Int == 7)
        #expect((file["later"] as? [String: Any])?["a"] as? [Double] == [1, 2.5])
        let entries = try #require(file["ratings"] as? [Any])
        #expect(entries.count == 3)
        let first = try #require(entries[0] as? [String: Any])
        #expect(first["mood"] as? String == "sunny")
        #expect(first["stars"] as? Int == 5)
        #expect((entries[1] as? [String: Any])?["stars"] as? String == "many")
        #expect(entries[2] as? String == "a note")
    }

    /// A field taken away (a comment deleted in Edit) leaves the file.
    @Test func aClearedFieldIsRemoved() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        try store.save(rating("2026-12-16T10:15:00Z", stars: 4, liked: "bold"), in: dir)
        try store.save(rating("2026-12-16T10:15:00Z", stars: 4), in: dir)
        let entry = try #require((try object(dir)["ratings"] as? [[String: Any]])?.first)
        #expect(entry["liked"] == nil)
    }

    @Test func aFileThatIsNotJSONIsSetAside() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        for broken in ["not json", "[1]", #"{"ratings": "gone"}"#] {
            try Data(broken.utf8).write(to: url(dir))
            #expect(store.ratings(in: dir).isEmpty)
            try store.save(rating("2026-12-16T10:15:00Z", stars: 3), in: dir)
            #expect(store.ratings(in: dir).count == 1)
            let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter { $0.hasPrefix("cover-feedback.unreadable-") }
            #expect(aside.count == 1)
            let kept = dir.appendingPathComponent(try #require(aside.first))
            #expect(try String(contentsOf: kept, encoding: .utf8) == broken)
            try FileManager.default.removeItem(at: kept)
            try FileManager.default.removeItem(at: url(dir))
        }
    }

    /// Present but not readable (permissions): the save fails and the file stays.
    @Test func aFileThatCannotBeReadIsNeverReplaced() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        try store.save(rating("2026-12-16T10:15:00Z", stars: 5, liked: "bold"), in: dir)
        let before = try Data(contentsOf: url(dir))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url(dir).path)
        #expect(throws: (any Error).self) {
            try store.save(rating("2026-12-16T12:00:00Z", stars: 1), in: dir)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(dir).path)
        #expect(try Data(contentsOf: url(dir)) == before)
    }

    @Test func aMeetingFolderIsNeverCreated() throws {
        let dir = try makeFolder()
        remove(dir)
        #expect(throws: CoverStoreError.self) { try store.save(rating("2026-12-16T10:15:00Z", stars: 5), in: dir) }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func starsAndCommentsAreKeptInBounds() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        try store.save(rating("2026-12-16T10:15:00Z", stars: 9, liked: "  \n ", disliked: String(repeating: "x", count: 900)), in: dir)
        let saved = try #require(store.ratings(in: dir).first)
        #expect(saved.stars == 5)
        #expect(saved.liked == nil)
        #expect(saved.disliked?.count == CoverRating.maxCommentCharacters)
        // A hand-edited count outside 1–5 is no rating.
        try Data(#"{"ratings":[{"cover_created_at":"2026-12-16T10:15:00Z","stars":0}]}"#.utf8).write(to: url(dir))
        #expect(store.ratings(in: dir).first?.stars == nil)
    }

    @Test func dislikedMeansFewStarsOrAComplaint() {
        #expect(rating("a", stars: 1).isDisliked)
        #expect(rating("a", stars: 2).isDisliked)
        #expect(!rating("a", stars: 3).isDisliked)
        #expect(rating("a", stars: 4, disliked: "too dark").isDisliked)
        #expect(!rating("a", stars: nil).isDisliked)
    }

    // MARK: - Whether the row asks

    @Test func theRowAsksOnlyForANewCoverNobodyRated() throws {
        let dir = try makeFolder()
        defer { remove(dir) }
        let covers = CoverStore()
        func state() -> CoverRatingState { CoverRatingState.of(meetingDir: dir) }
        #expect(state() == .none)

        let cover = record("2026-12-16T10:15:00Z")
        try Data("x".utf8).write(to: dir.appendingPathComponent("cover.jpg"))
        #expect(state() == .none)   // a picture with no record: dropped in
        try covers.writeRecord(cover, in: dir)
        #expect(state() == .ask(cover))

        var dismissed = CoverRating(of: cover)
        dismissed.dismissedAt = "2026-12-16T10:16:00Z"
        try store.save(dismissed, in: dir)
        #expect(state() == .dismissed(cover))
        let rated = rating("2026-12-16T10:15:00Z", stars: 4)
        try store.save(rated, in: dir)
        #expect(state() == .rated(cover, rated))

        // The next cover asks again.
        let next = record("2026-12-16T12:00:00Z", style: .oneStory)
        try covers.writeRecord(next, in: dir)
        #expect(state() == .ask(next))

        for old in ["clay", "sketch", "illustration", "animation", "someday"] {
            var record = next
            record.style = old
            try covers.writeRecord(record, in: dir)
            #expect(state() == .none, "\(old)")
        }
        try covers.writeRecord(CoverRecord(state: .skipped, style: "one-set", createdAt: "2026-12-16T12:00:00Z"), in: dir)
        #expect(state() == .none)

        // A dropped-in cover.png under a drawn record is not the drawn picture.
        try covers.writeRecord(next, in: dir)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("cover.jpg"))
        #expect(state() == .none)
        try Data("x".utf8).write(to: dir.appendingPathComponent("cover.png"))
        #expect(state() == .none)
    }

    @Test func aStateNamesItsCover() {
        let record = CoverRecord(state: .drawn, style: "one-set", createdAt: "2026-12-01T11:00:00Z")
        #expect(CoverRatingState.none.record == nil)
        #expect(CoverRatingState.ask(record).record == record)
        #expect(CoverRatingState.dismissed(record).record == record)
        #expect(CoverRatingState.rated(record, CoverRating(of: record)).record == record)
    }
}
