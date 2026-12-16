import Testing
import Foundation
@testable import KleothCore

/// `cover.json`'s shape (design doc 2026-09-24 §4.1, covers looks and rating
/// design §7): the acronym-free keys under MeetingStore's snake_case strategies, and the `created_at` stamp
/// the Usage tally reads back.
@Suite struct CoverRecordTests {
    @Test func fullRecordEncodesExactlyItsSnakeCaseKeys() throws {
        let record = CoverRecord(
            state: .drawn,
            reason: "sensitive",
            engine: CoverEngine.openRouter.rawValue,
            model: "google/gemini-3.1-flash-lite-image",
            style: CoverStyle.oneSetWords.rawValue,
            scene: "A lighthouse keeper's desk covered in charts.",
            sceneProvider: "claude-code",
            sceneModel: "claude-haiku",
            createdAt: "2026-09-24T10:00:00Z",
            cost: 0.041,
            seconds: 7.5,
            subject: "the lamp",
            topics: [CoverTopic(topic: "the lamp", share: 60, icon: "a brass lamp", word: "LAMP")],
            stage: "a rocky shore",
            hero: "a brass lamp",
            look: "stained glass",
            word: "LAMP"
        )
        let data = try MeetingStore.makeEncoder().encode(record)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == [
            "state", "reason", "engine", "model", "style", "scene",
            "scene_provider", "scene_model", "created_at", "cost", "seconds",
            "subject", "topics", "stage", "hero", "look", "word",
        ])
        let topic = try #require((object["topics"] as? [[String: Any]])?.first)
        #expect(Set(topic.keys) == ["topic", "share", "icon", "word"])
        let back = try MeetingStore.makeDecoder().decode(CoverRecord.self, from: data)
        #expect(back == record)
    }

    /// Model ids carry a slash (`google/gemini-…`); the file is read by people
    /// and hand-edited, so it must not come out as `google\/gemini-…`.
    @Test func slashesAreNotEscaped() throws {
        let record = CoverRecord(state: .drawn, model: "google/gemini-3.1-flash-lite-image", createdAt: "2026-09-24T10:00:00Z")
        let text = String(decoding: try MeetingStore.makeEncoder().encode(record), as: UTF8.self)
        #expect(text.contains(#""model" : "google/gemini-3.1-flash-lite-image""#))
        #expect(!text.contains(#"\/"#))
    }

    @Test func minimalRecordDecodes() throws {
        let json = #"{"state":"removed","created_at":"2026-09-24T10:00:00Z"}"#
        let record = try MeetingStore.makeDecoder().decode(CoverRecord.self, from: Data(json.utf8))
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-09-24T10:00:00Z"))
        #expect(record.state == .removed)
        #expect(record.createdAt == "2026-09-24T10:00:00Z")
        #expect(record.createdDate == expected)
        #expect(record.reason == nil)
        #expect(record.engine == nil)
        #expect(record.model == nil)
        #expect(record.style == nil)
        #expect(record.scene == nil)
        #expect(record.sceneProvider == nil)
        #expect(record.sceneModel == nil)
        #expect(record.cost == nil)
        #expect(record.seconds == nil)
    }

    @Test func theLegendSaysWhatStandsForWhat() {
        var record = CoverRecord(state: .drawn, scene: "Two otters stack pebbles.", createdAt: "2026-12-16T10:00:00Z")
        #expect(record.legend == "Two otters stack pebbles.")
        record.hero = "a striped lighthouse"
        #expect(record.legend == "a striped lighthouse")
        record.subject = "the lamp"
        #expect(record.legend == "the lamp: a striped lighthouse")
        record.subject = nil
        record.topics = [CoverTopic(topic: "the pier", icon: "a pier"), CoverTopic(topic: "gulls", icon: "a white gull")]
        #expect(record.legend == "the pier: a striped lighthouse\ngulls: a white gull")
        #expect(CoverRecord(state: .removed, createdAt: "x").legend == nil)
    }

    /// A cover from Kleoth ≤ 0.8, as it wrote the file: it decodes whole, keeps
    /// its style's name, and is none of today's looks.
    @Test func aRecordOfAnOldStyleStillDecodes() throws {
        for (style, name) in [("animation", "Animation"), ("illustration", "Illustration"), ("sketch", "Sketch"), ("clay", "Clay")] {
            let json = """
            {"cost": 0.034, "created_at": "2026-10-02T09:30:00Z", "engine": "codex", "model": "", "scene": "Two otters stack pebbles.",
             "scene_model": "sonnet", "scene_provider": "claude-code", "seconds": 51.2, "state": "drawn", "style": "\(style)"}
            """
            let record = try MeetingStore.makeDecoder().decode(CoverRecord.self, from: Data(json.utf8))
            #expect(record.state == .drawn)
            #expect(record.style == style)
            #expect(record.coverStyle == nil)
            #expect(CoverStyle.displayName(forStored: try #require(record.style)) == name)
            #expect(record.scene == "Two otters stack pebbles.")
            #expect(record.hero == nil && record.topics == nil && record.look == nil)
            // Written back, nothing is added.
            let again = try MeetingStore.makeEncoder().encode(record)
            let object = try #require(try JSONSerialization.jsonObject(with: again) as? [String: Any])
            #expect(object.count == 10)
        }
    }

    @Test func timestampRoundTrips() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000.4)
        let record = CoverRecord(state: .drawn, createdAt: CoverRecord.timestamp(date))
        // Whole seconds are stored: the fraction is dropped, the second survives.
        #expect(record.createdDate == Date(timeIntervalSince1970: 1_790_000_000))

        // With time, in UTC: the stamp reads back exactly.
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-09-24T10:00:00Z"))
        #expect(CoverRecord.timestamp(noon) == "2026-09-24T10:00:00Z")
    }
}
