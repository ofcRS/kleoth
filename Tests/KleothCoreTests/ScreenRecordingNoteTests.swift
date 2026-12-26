import Foundation
import Testing
@testable import KleothCore

@Suite struct ScreenRecordingNoteTests {
    private func note(_ reason: ScreenRecordingStopReason = .user, denied: Bool = false, captured: Bool = true, gaps: [(Double, Double)] = [],
                      lostAt: Double? = nil) -> String? {
        let summary = ScreenRecordingSummary(
            url: URL(fileURLWithPath: "/tmp/screen.mp4"), duration: 300, fileSizeBytes: 1, videoFramesAppended: 1, droppedFrames: 0, micCaptured: captured,
            micGaps: gaps.map { .init(at: $0.0, duration: $0.1) }, stopReason: reason)
        return ScreenRecordingNote.text(summary, microphoneDenied: denied, microphoneLostAt: lostAt)
    }

    @Test func sentences() {
        #expect(note() == nil && note(.quit) == nil)
        #expect(note(.displayLost) == "The display was disconnected, and the recording stopped.")
        #expect(note(.systemStoppedStream) == "macOS stopped the recording: the display went away, or sharing was stopped.")
        #expect(note(captured: false) == "Without a microphone.")
        #expect(note(denied: true, captured: false) == "Without a microphone: not allowed in macOS.")
        #expect(note(lostAt: 192) == "The microphone dropped out at 3:12.")
    }

    @Test func theLongestGap() {
        let short = ScreenRecordingDefaults.micGapReportThreshold / 2
        #expect(note(gaps: [(10, short)]) == nil)
        #expect(note(gaps: [(10, 1), (192, 1.24), (250, 0.9)]) == "The microphone was gone for 1.2 s at 3:12.")
    }

    @Test func bothThings() {
        #expect(note(.displayLost, captured: false) == "The display was disconnected, and the recording stopped. Without a microphone.")
    }

    @Test func staysWithTheRecording() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-note-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let movie = dir.appendingPathComponent("screen.mp4")
        try ScreenRecordingStore.saveRecord(ScreenRecordingRecord(durationSecs: 3, note: "Without a microphone."), for: movie)
        var record = try #require(ScreenRecordingStore.loadRecord(for: movie))
        #expect(record.note == "Without a microphone.")
        // As a transcription writes it.
        record.words = [RecordingWord(text: "a", start: 0, end: 1)]
        try ScreenRecordingStore.saveRecord(record, for: movie)
        #expect(ScreenRecordingStore.loadRecord(for: movie)?.note == "Without a microphone.")

        // A file from before has none, and a record without one doesn't write the key.
        try Data(#"{"schema_version": 1, "words": []}"#.utf8).write(to: ScreenRecordingFileNaming.sidecarURL(for: movie))
        #expect(ScreenRecordingStore.loadRecord(for: movie)?.note == nil)
        #expect(!String(decoding: try ScreenRecordingStore.encoder.encode(ScreenRecordingRecord()), as: UTF8.self).contains("note"))
    }
}
