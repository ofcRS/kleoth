import AVFoundation
import Foundation
import Testing
@testable import KleothCore

/// A meetings folder in a fresh temp directory, filled with invented meetings
/// written the way Kleoth writes them (`meta.json`, `summary.json`, a raw
/// Scribe `transcript.json`, `speakers.json`).
final class LibraryFixture {
    let root: URL
    let cache: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-library-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Kleoth", isDirectory: true)
        cache = base.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Deletes the folder; call it in a `defer` (which also keeps the fixture
    /// alive while the test reads its folder).
    func remove() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    var library: MeetingLibrary { MeetingLibrary(root: root) }

    func index() -> MeetingSearchIndex { MeetingSearchIndex(library: library, cacheDirectory: cache) }

    struct Turn {
        var speaker: String
        var start: Double
        var text: String
    }

    /// Writes one meeting folder; returns it.
    @discardableResult
    func meeting(
        _ name: String,
        title: String? = "Invented sync",
        startedAt: String? = nil,
        participants: [String] = [],
        tier: String? = "sota-scribe",
        duration: Double? = 1_800,
        summary: [String: Any]? = nil,
        turns: [Turn]? = nil,
        speakers: [String: String]? = nil,
        context: [String: Any]? = nil,
        audio: Int? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let title {
            var meta: [String: Any] = [
                "title": title,
                "date": startedAt.map { String($0.prefix(10)) } ?? Self.day(of: name),
                "participants": participants,
                "consent_acknowledged": true,
            ]
            if let startedAt { meta["started_at"] = startedAt }
            if let tier, turns != nil { meta["transcript_tier"] = tier }
            if let duration {
                meta["cost"] = ["transcription_usd": 0.12, "summary_usd": 0.01, "audio_duration_secs": duration]
            }
            if let context { meta["context"] = context }
            try write(meta, to: dir.appendingPathComponent("meta.json"))
        }
        if let summary { try write(summary, to: dir.appendingPathComponent("summary.json")) }
        if let turns { try write(Self.scribe(turns), to: dir.appendingPathComponent("transcript.json")) }
        if let speakers { try write(["names": speakers], to: dir.appendingPathComponent("speakers.json")) }
        if let audio {
            try Data(repeating: 7, count: audio).write(to: dir.appendingPathComponent("meeting.m4a"))
        }
        return dir
    }

    static func summary(
        tldr: String, overview: String? = nil, actionItems: [(String, String, String?)] = [],
        highlights: [String: [String]] = [:], title: String? = nil
    ) -> [String: Any] {
        var object: [String: Any] = [
            "tldr": tldr,
            "overview": overview ?? "",
            "action_items": actionItems.map { owner, task, due -> [String: Any] in
                var item: [String: Any] = ["owner": owner, "task": task]
                if let due { item["due"] = due }
                return item
            },
            "per_speaker_highlights": highlights.keys.sorted().map { ["speaker": $0, "highlights": highlights[$0]!] },
        ]
        if let title { object["title"] = title }
        return object
    }

    /// A raw Scribe answer: one word token per word, spacing between them,
    /// each turn's words a quarter second apart.
    static func scribe(_ turns: [Turn]) -> [String: Any] {
        var words: [[String: Any]] = []
        for turn in turns {
            let parts = turn.text.split(separator: " ")
            for (index, part) in parts.enumerated() {
                let start = turn.start + Double(index) * 0.25
                if index > 0 {
                    words.append(["text": " ", "start": start - 0.05, "end": start, "type": "spacing", "speaker_id": turn.speaker])
                }
                words.append(["text": String(part), "start": start, "end": start + 0.2, "type": "word", "speaker_id": turn.speaker])
            }
        }
        return ["text": turns.map(\.text).joined(separator: " "), "language_code": "en", "words": words]
    }

    /// A real AAC `.m4a` of `seconds` of a quiet tone (decodable, unlike `audio:`'s filler bytes).
    static func writeAudio(seconds: Double, to url: URL) throws {
        let rate = 16_000.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = 0.1 * sinf(Float(index) * 0.05) }
        try file.write(from: buffer)
    }

    func write(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
    }

    private static func day(of name: String) -> String {
        guard name.hasPrefix("meeting-") else { return "2026-01-01" }
        return String(name.dropFirst("meeting-".count).prefix(10))
    }
}
