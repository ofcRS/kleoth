import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// How `Recorder` hands the "Check that" tail to its two lanes and lets go
/// of it (live-check design §3.2), with fake lanes in place of the devices.
@Suite struct RecorderTailTests {
    final class FakeLanes: RecorderLanes {
        var failSystem = false
        var failMic = false
        private(set) var systemTail: LaneTail?
        private(set) var micTail: LaneTail?
        private(set) var systemRunning = false
        private(set) var micRunning = false
        private(set) var systemStarts = 0
        private(set) var micStarts = 0
        /// The last lane handed to the system tap, without keeping it.
        private(set) weak var handedSystemLane: LaneTail?

        struct Refused: Error {}

        var levels: AudioLevels { .zero }
        var micWriteFailed: Bool { false }
        var micFramesWritten: Int64 { 0 }
        var systemFramesWritten: Int64 { 0 }

        func startSystem(writingTo url: URL, anchor: Double, tail: LaneTail?) throws {
            systemStarts += 1
            handedSystemLane = tail
            if failSystem { throw Refused() }
            systemTail = tail
            systemRunning = true
        }

        func startMic(writingTo url: URL, anchor: Double, inputDeviceId: String?, tail: LaneTail?) throws {
            micStarts += 1
            if failMic { throw Refused() }
            micTail = tail
            micRunning = true
        }

        func stopMic() {
            micRunning = false
            micTail = nil
        }

        func stopSystem() {
            systemRunning = false
            systemTail = nil
        }
    }

    private func outputDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-recorder-\(UUID().uuidString)")
    }

    @Test func eachLaneGetsItsHalfOfTheTailAndStopReleasesIt() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lanes = FakeLanes()
        let recorder = Recorder(lanes: lanes)
        recorder.liveTailSeconds = 30
        try recorder.start(outputDir: dir)
        weak var tail = recorder.liveTail
        #expect(tail != nil)
        #expect(lanes.micTail === recorder.liveTail?.mic)
        #expect(lanes.systemTail === recorder.liveTail?.system)
        #expect(recorder.liveTail?.seconds == 30)

        try recorder.stop()
        #expect(recorder.liveTail == nil)
        #expect(!lanes.micRunning && !lanes.systemRunning)
        // Nothing else held it: the minutes of audio are freed with the meeting.
        #expect(tail == nil)
    }

    @Test func noTailWhenTheFeatureIsOff() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lanes = FakeLanes()
        let recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        #expect(recorder.liveTail == nil)
        #expect(lanes.micTail == nil && lanes.systemTail == nil)
        #expect(lanes.micRunning && lanes.systemRunning)
        try recorder.stop()
    }

    @Test func aMicThatFailsToStartReleasesTheTailAndTheSystemTap() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lanes = FakeLanes()
        lanes.failMic = true
        let recorder = Recorder(lanes: lanes)
        recorder.liveTailSeconds = 30
        #expect(throws: FakeLanes.Refused.self) { try recorder.start(outputDir: dir) }
        #expect(lanes.systemStarts == 1)
        #expect(recorder.liveTail == nil)
        #expect(!lanes.systemRunning)
        #expect(lanes.systemTail == nil)
        // The tail made for the failed start is gone (its lane went with it).
        #expect(lanes.handedSystemLane == nil)
        // The next start makes a fresh tail.
        lanes.failMic = false
        try recorder.start(outputDir: dir)
        #expect(recorder.liveTail != nil)
        #expect(lanes.micTail === recorder.liveTail?.mic)
        try recorder.stop()
    }

    @Test func aSystemTapThatFailsToStartNeverStartsTheMic() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lanes = FakeLanes()
        lanes.failSystem = true
        let recorder = Recorder(lanes: lanes)
        recorder.liveTailSeconds = 30
        #expect(throws: FakeLanes.Refused.self) { try recorder.start(outputDir: dir) }
        #expect(recorder.liveTail == nil)
        #expect(lanes.micStarts == 0)
    }
}
