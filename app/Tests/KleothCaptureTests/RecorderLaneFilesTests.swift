import AVFoundation
import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// Where `Recorder` has its lanes write while a meeting records, and what its
/// stop leaves (docs/plans/2026-12-07-unfinished-meetings.md): lanes that
/// write real AAC to the URLs they are handed, in place of the devices.
@Suite struct RecorderLaneFilesTests {
    /// Writes a tone to each lane's URL at start and keeps the file open
    /// until stop, like a capture.
    final class WritingLanes: RecorderLanes {
        let micRate: Double
        let micFrames: Int
        let systemFrames: Int
        var failMic = false
        private(set) var micURL: URL?
        private(set) var systemURL: URL?
        private var micFile: AVAudioFile?
        private var systemFile: AVAudioFile?
        private(set) var micFramesWritten: Int64 = 0
        private(set) var systemFramesWritten: Int64 = 0

        struct Refused: Error {}

        init(micRate: Double = 16_000, micFrames: Int, systemFrames: Int) {
            self.micRate = micRate
            self.micFrames = micFrames
            self.systemFrames = systemFrames
        }

        var levels: AudioLevels { .zero }
        var micWriteFailed: Bool { false }

        func startSystem(writingTo url: URL, anchor: Double, tail: LaneTail?) throws {
            systemURL = url
            let file = try AVAudioFile(
                forWriting: url, settings: AudioFormat.aacSettings(sampleRate: 48_000, channels: 2),
                commonFormat: .pcmFormatFloat32, interleaved: true
            )
            systemFramesWritten = Int64(try Self.write(file, frames: systemFrames))
            systemFile = file
        }

        func startMic(writingTo url: URL, anchor: Double, inputDeviceId: String?, tail: LaneTail?) throws {
            micURL = url
            if failMic { throw Refused() }
            let file = try AudioFormat.openAACFile(at: url, sampleRate: micRate, channels: 1)
            micFramesWritten = Int64(try Self.write(file, frames: micFrames))
            micFile = file
        }

        func stopMic() { micFile = nil }
        func stopSystem() { systemFile = nil }

        private static func write(_ file: AVAudioFile, frames total: Int) throws -> Int {
            let format = file.processingFormat
            var written = 0
            while written < total {
                let count = min(4096, total - written)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let planes = buffer.floatChannelData else { throw Refused() }
                buffer.frameLength = AVAudioFrameCount(count)
                let channels = Int(format.channelCount)
                for frame in 0..<count {
                    let sample = Float(0.3 * sin(2 * .pi * 330 * Double(written + frame) / format.sampleRate))
                    if format.isInterleaved {
                        for channel in 0..<channels { planes[0][frame * channels + channel] = sample }
                    } else {
                        for channel in 0..<channels { planes[channel][frame] = sample }
                    }
                }
                try file.write(from: buffer)
                written += count
            }
            return written
        }
    }

    private func outputDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-recorder-files-\(UUID().uuidString)")
            .appendingPathComponent("meeting-2026-12-07-101500")
    }

    @Test func lanesRecordUnderTheirInFlightNamesAndStopLeavesTheUsualFiles() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let lanes = WritingLanes(micFrames: 33_333, systemFrames: 100_001)
        let recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)

        #expect(lanes.micURL?.lastPathComponent == "mic.recording.aac")
        #expect(lanes.systemURL?.lastPathComponent == "system.recording.aac")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("mic.m4a").path))

        try recorder.stop()

        // After a normal stop the folder holds what it always did.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["mic.m4a", "system.m4a"])
        let mic = try AVAudioFile(forReading: dir.appendingPathComponent("mic.m4a"))
        let system = try AVAudioFile(forReading: dir.appendingPathComponent("system.m4a"))
        // Exactly the frames each lane wrote: the stop trims the encoder's padding.
        #expect(mic.length == 33_333)
        #expect(mic.processingFormat.sampleRate == 16_000)
        #expect(system.length == 100_001)
        #expect(system.processingFormat.channelCount == 2)
        #expect(recorder.laneOutcomes[Recorder.micFileName] == .finished(packets: mic.length.packets, frames: 33_333))
        #expect(Recorder.holdsAudio(dir.appendingPathComponent("mic.m4a")))
    }

    @Test func stopCaptureClosesTheLanesWithoutFinishingThem() throws {
        // The quit's synchronous part: every frame on disk, readable, the
        // `.m4a` left to the finish that may or may not get its turn.
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let lanes = WritingLanes(micFrames: 20_000, systemFrames: 60_000)
        let recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)

        let frames = try #require(recorder.stopCapture())
        #expect(frames == Recorder.LaneFrames(mic: 20_000, system: 60_000))
        #expect(recorder.stopCapture() == nil)   // idempotent
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names == ["mic.recording.aac", "system.recording.aac"])
        // Closed: both read back whole (the encoder's priming in front).
        #expect(try AVAudioFile(forReading: dir.appendingPathComponent("mic.recording.aac")).length >= 20_000)

        let outcomes = Recorder.finishLaneFiles(in: dir, frames: frames)
        #expect(outcomes.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["mic.m4a", "system.m4a"])
        #expect(try AVAudioFile(forReading: dir.appendingPathComponent("system.m4a")).length == 60_000)
    }

    @Test func aLaneTheStopCouldNotFinishIsTriedOnceMore() throws {
        // A passing file-system error on the first finish: the second try
        // makes the `.m4a`. Two failures leave the in-flight file for the
        // next launch.
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let lanes = WritingLanes(micFrames: 20_000, systemFrames: 60_000)
        let recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        let frames = try #require(recorder.stopCapture())

        var calls: [String: Int] = [:]
        let outcomes = Recorder.finishLaneFiles(in: dir, frames: frames) { inFlight, final, count in
            calls[final.lastPathComponent, default: 0] += 1
            if final.lastPathComponent == Recorder.micFileName, calls[final.lastPathComponent] == 1 {
                return .unreadable("a passing error")
            }
            if final.lastPathComponent == Recorder.systemFileName {
                return .unreadable("still failing")
            }
            return CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: count)
        }

        #expect(calls == [Recorder.micFileName: 2, Recorder.systemFileName: 2])
        #expect(outcomes[Recorder.micFileName]?.isFinished == true)
        #expect(outcomes[Recorder.systemFileName] == .unreadable("still failing"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["mic.m4a", "system.recording.aac"])
    }

    @Test func aStartThatFailsLeavesNoLaneBehind() throws {
        let dir = outputDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let lanes = WritingLanes(micFrames: 1_000, systemFrames: 4_800)
        lanes.failMic = true
        let recorder = Recorder(lanes: lanes)
        #expect(throws: WritingLanes.Refused.self) { try recorder.start(outputDir: dir) }
        // The system lane had started: its few frames are not a meeting.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}

private extension Int64 {
    /// AAC packets a lane of this many frames is written in (priming in front).
    var packets: Int64 { (self + CaptureLaneFile.encoderPrimingFrames + 1023) / 1024 }
}
