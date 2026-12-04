import Testing
import Foundation
@testable import KleothCore

/// `live-help.json` (live-check design §3.9) and the tail ring (§3.2).
@Suite struct LiveCheckRecordTests {
    private func meetingDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func entry(_ number: Int, outcome: String = "answered", thread: String? = "mcp:t1") -> LiveCheckEntry {
        LiveCheckEntry(
            askedAt: "2026-12-03T14:05:00+01:00", number: number, windowStart: 0, windowEnd: 300, newFrom: 0,
            audioSeconds: 300, transcriptionCost: LiveCheckRecordStore.cost(audioSeconds: 300), transcriptionSeconds: 4.2,
            charactersSent: 4_000, agentSeconds: 13.1, exitStatus: 0, outcome: outcome, error: nil,
            answer: "Say: Done.", startedThread: number == 1, isRetry: false, threadId: thread
        )
    }

    @Test func appendsAndListsEveryThreadNeverOverwritingOne() throws {
        let dir = try meetingDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveCheckRecordStore(meetingDir: dir)
        try store.append(entry(1))
        try store.append(entry(2, outcome: "unreachable", thread: nil))
        try store.append(entry(3))
        // The connection changed: a second thread joins the list.
        try store.append(entry(1, thread: "mcp:t2"))
        let log = try #require(store.load())
        #expect(log.threads == ["mcp:t1", "mcp:t2"])
        #expect(log.checks.map(\.number) == [1, 2, 3, 1])
        #expect(log.checks.map(\.threadId) == ["mcp:t1", nil, "mcp:t1", "mcp:t2"])
        #expect(log.checks[0] == entry(1))
        // A file without the list (or the checks) still reads.
        try #"{"checks":[]}"#.write(to: store.url, atomically: true, encoding: .utf8)
        #expect(store.load() == LiveCheckLog())
    }

    @Test func storedKeysAreSnakeCase() throws {
        let dir = try meetingDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveCheckRecordStore(meetingDir: dir)
        var adopted = entry(1)
        adopted.adoptedThread = true
        try store.append(adopted)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        for key in ["\"threads\"", "\"thread_id\"", "\"adopted_thread\"", "\"asked_at\"", "\"window_start\"", "\"window_end\"",
                    "\"new_from\"", "\"characters_sent\"",
                    "\"transcription_seconds\"", "\"agent_seconds\"", "\"exit_status\"", "\"transcription_cost\"",
                    "\"started_thread\"", "\"is_retry\"", "\"audio_seconds\""] {
            #expect(text.contains(key), "missing \(key)")
        }
        #expect(store.url.lastPathComponent == "live-help.json")
    }

    /// Presses, the preparation and background chunks share the file,
    /// told apart by `kind` (§11); a file from before has no kind: presses.
    @Test func entriesSayWhatKindTheyAre() throws {
        let dir = try meetingDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveCheckRecordStore(meetingDir: dir)
        var chunk = entry(1, thread: nil)
        chunk.kind = LiveCheckEntry.Kind.chunk
        chunk.heardThrough = 148.6
        chunk.gapSeconds = 12
        var press = entry(1)
        press.linesSent = 40
        press.cutBefore = 600
        try store.append(chunk)
        try store.append(press)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        for key in ["\"kind\" : \"chunk\"", "\"kind\" : \"press\"", "\"heard_through\"", "\"gap_seconds\"", "\"lines_sent\"", "\"cut_before\""] {
            #expect(text.contains(key), "missing \(key)")
        }
        #expect(store.load()?.checks.map(\.kind) == ["chunk", "press"])

        let old = #"{"threads":["mcp:t1"],"checks":[{"asked_at":"2026-12-03T14:05:00+01:00","number":1,"window_start":0,"window_end":300,"new_from":0,"audio_seconds":300,"characters_sent":10,"outcome":"answered","started_thread":true,"is_retry":false}]}"#
        try old.write(to: store.url, atomically: true, encoding: .utf8)
        let read = try #require(store.load()?.checks.first)
        #expect(read.kind == nil)
        #expect(read.heardThrough == nil)
    }

    @Test func anUnreadableFileIsSetAsideNotOverwritten() throws {
        let dir = try meetingDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveCheckRecordStore(meetingDir: dir)
        try "not json".write(to: store.url, atomically: true, encoding: .utf8)
        try store.append(entry(1))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("live-help.unreadable-") })
        #expect(store.load()?.checks.count == 1)
    }

    @Test func costIsTheScribeListPrice() {
        #expect(abs(LiveCheckRecordStore.cost(audioSeconds: 3600) - TranscriptTier.scribeUSDPerHour) < 1e-9)
    }
}

@Suite struct PCMTailRingTests {
    private func append(_ ring: PCMTailRing, _ values: [Float]) {
        values.withUnsafeBufferPointer { ring.append($0) }
    }

    private func read(_ ring: PCMTailRing, from: Int64, count: Int) -> (samples: [Float], held: Int) {
        var out = [Float](repeating: .nan, count: count)
        let held = out.withUnsafeMutableBufferPointer { ring.read(from: from, count: count, into: $0.baseAddress!) }
        return (out, held)
    }

    @Test func readsBackWhatWasWrittenAsSixteenBit() {
        let ring = PCMTailRing(capacity: 10)
        append(ring, [0, 0.5, -0.5, 1, -1, 2])
        let (samples, held) = read(ring, from: 0, count: 6)
        #expect(held == 6)
        #expect(samples.map { ($0 * 1000).rounded() / 1000 } == [0, 0.5, -0.5, 1, -1, 1])
    }

    @Test func keepsOnlyTheNewestCapacitySamples() {
        let ring = PCMTailRing(capacity: 4)
        append(ring, [0.1, 0.2, 0.3])
        append(ring, [0.4, 0.5, 0.6])
        #expect(ring.writeCursor == 6)
        #expect(ring.oldest == 2)
        let (samples, held) = read(ring, from: 0, count: 8)
        #expect(held == 4)
        #expect(samples.map { ($0 * 10).rounded() / 10 } == [0, 0, 0.3, 0.4, 0.5, 0.6, 0, 0])
    }

    @Test func aBufferLargerThanTheRingKeepsItsTail() {
        let ring = PCMTailRing(capacity: 3)
        append(ring, [0.1, 0.2, 0.3, 0.4, 0.5])
        #expect(ring.writeCursor == 5)
        #expect(read(ring, from: 2, count: 3).samples.map { ($0 * 10).rounded() / 10 } == [0.3, 0.4, 0.5])
    }

    @Test func silenceFillMovesTheClockAndClearsOldSamples() {
        let ring = PCMTailRing(capacity: 4)
        append(ring, [0.5, 0.5, 0.5, 0.5])
        ring.fillSilence(through: 6)
        #expect(ring.writeCursor == 6)
        append(ring, [0.25])
        let (samples, held) = read(ring, from: 3, count: 4)
        #expect(held == 4)
        #expect(samples.map { ($0 * 100).rounded() / 100 } == [0.5, 0, 0, 0.25])
        ring.fillSilence(through: 2)   // never backwards
        #expect(ring.writeCursor == 7)
    }

    @Test func envelopeIsPerHopRMS() {
        let samples: [Float] = [1, -1, 1, -1, 0.5, 0.5]
        let envelope = LiveCheckAudio.envelope(samples, sampleRate: 4, hopSeconds: 1)
        #expect(envelope == [1, 0.5])
        #expect(LiveCheckAudio.rms([3, 4][...]) == Float(12.5).squareRoot())
    }
}
