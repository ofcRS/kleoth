import AVFoundation
import AudioToolbox
import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// A meeting lane written as ADTS while it records and finished into its
/// `.m4a` at stop (`CaptureLaneFile`, docs/plans/2026-12-07-unfinished-meetings.md),
/// on synthetic tones only — no microphone.
@Suite struct CaptureLaneFileTests {
    /// The three shapes a lane comes in: a headset microphone, a MacBook's,
    /// and the system tap (interleaved, as `SystemAudioTap` opens its file).
    struct Shape: Sendable, CustomStringConvertible {
        let rate: Double
        let channels: Int
        let interleaved: Bool
        var description: String { "\(Int(rate)) Hz × \(channels)\(interleaved ? " interleaved" : "")" }
    }

    static let shapes = [
        Shape(rate: 16_000, channels: 1, interleaved: false),
        Shape(rate: 44_100, channels: 1, interleaved: false),
        Shape(rate: 48_000, channels: 2, interleaved: true),
    ]

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-lane-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Opens a lane file the way the captures do: the file type from the
    /// extension (`.aac` = ADTS), AAC at `AudioFormat.aacSettings`.
    private func openLane(_ url: URL, _ shape: Shape) throws -> AVAudioFile {
        try AVAudioFile(
            forWriting: url,
            settings: AudioFormat.aacSettings(sampleRate: shape.rate, channels: shape.channels),
            commonFormat: .pcmFormatFloat32,
            interleaved: shape.interleaved
        )
    }

    /// Writes `frames` of a warbling tone in tap-sized buffers.
    private func writeTone(_ file: AVAudioFile, _ shape: Shape, frames total: Int, from start: Int = 0) throws {
        let format = file.processingFormat
        var written = 0
        while written < total {
            let count = min(4096, total - written)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let planes = try #require(buffer.floatChannelData)
            for frame in 0..<count {
                let t = Double(start + written + frame) / shape.rate
                let sample = Float(0.3 * sin(2 * .pi * 220 * t) * (0.6 + 0.4 * sin(2 * .pi * 3 * t)))
                for channel in 0..<shape.channels {
                    if shape.interleaved {
                        planes[0][frame * shape.channels + channel] = sample
                    } else {
                        planes[channel][frame] = sample
                    }
                }
            }
            try file.write(from: buffer)
            written += count
        }
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
    }

    private func packetTable(_ url: URL) throws -> AudioFilePacketTableInfo {
        var file: AudioFileID?
        #expect(AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr)
        let opened = try #require(file)
        defer { AudioFileClose(opened) }
        var table = AudioFilePacketTableInfo()
        var size = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        #expect(AudioFileGetProperty(opened, kAudioFilePropertyPacketTableInfo, &size, &table) == noErr)
        return table
    }

    // MARK: - A normal stop

    @Test(arguments: shapes)
    func aFinishedLaneIsTheFileADirectWriteMakes(_ shape: Shape) throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Not a whole number of AAC packets, so the end is trimmed too.
        let frames = Int(shape.rate * 3) + 777
        let direct = dir.appendingPathComponent("direct.m4a")
        do { try writeTone(try openLane(direct, shape), shape, frames: frames) }
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        #expect(inFlight.lastPathComponent == "mic.recording.aac")
        do { try writeTone(try openLane(inFlight, shape), shape, frames: frames) }

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: Int64(frames))

        guard case .finished = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
        let directSamples = try samples(direct)
        let finishedSamples = try samples(final)
        #expect(finishedSamples.count == frames)
        #expect(finishedSamples == directSamples)
        let directTable = try packetTable(direct)
        let finishedTable = try packetTable(final)
        #expect(finishedTable.mNumberValidFrames == directTable.mNumberValidFrames)
        #expect(finishedTable.mPrimingFrames == directTable.mPrimingFrames)
        #expect(finishedTable.mRemainderFrames == directTable.mRemainderFrames)
        let finishedFile = try AVAudioFile(forReading: final)
        #expect(finishedFile.processingFormat.sampleRate == shape.rate)
        #expect(Int(finishedFile.processingFormat.channelCount) == shape.channels)
        // Nothing left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["direct.m4a", "mic.m4a"])
    }

    @Test func theEncoderPrimesAsTheFinishAssumes() throws {
        // `CaptureLaneFile.encoderPrimingFrames` is Apple's AAC-LC priming
        // (TN2258); a direct write records it in its packet table.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        for shape in Self.shapes {
            let url = dir.appendingPathComponent("prime-\(Int(shape.rate)).m4a")
            do { try writeTone(try openLane(url, shape), shape, frames: 5_000) }
            #expect(Int64(try packetTable(url).mPrimingFrames) == CaptureLaneFile.encoderPrimingFrames)
        }
    }

    @Test func aFrameCountThatDoesNotFitThePacketsTrimsNothing() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[0]
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        do { try writeTone(try openLane(inFlight, shape), shape, frames: 20_000) }

        // A count from a capture whose write failed half way: more frames
        // than the packets hold.
        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: 90_000)

        guard case .finished(let packets, let frames) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(frames == packets * 1024 - CaptureLaneFile.encoderPrimingFrames)
        #expect(try AVAudioFile(forReading: final).length == frames)
    }

    // MARK: - A lane cut by a kill

    /// What a `kill -9` leaves: the bytes on disk while the writer is still
    /// open (nothing the writer buffers in the process survives it).
    private func cutWhileOpen(_ shape: Shape, url: URL, frames: Int) throws -> Data {
        let file = try openLane(url, shape)
        return try withExtendedLifetime(file) {
            try writeTone(file, shape, frames: frames)
            return try Data(contentsOf: url)   // the writer is still open here
        }
    }

    @Test func anM4ACutBeforeItsEndCannotBeOpened() throws {
        // The 0.7.0 failure this design removes: the `.m4a` index is written
        // at close, so a lane cut before it is unreadable.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[0]
        let cut = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.m4a"), frames: 160_000)
        let copy = dir.appendingPathComponent("cut.m4a")
        try cut.write(to: copy)
        #expect(cut.count > 4_000)
        #expect((try? AVAudioFile(forReading: copy)) == nil)
    }

    @Test(arguments: shapes)
    func anADTSLaneCutWhileOpenIsFinishedUpToItsLastFrame(_ shape: Shape) throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = Int(shape.rate * 4)
        let cut = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: frames)
        let final = dir.appendingPathComponent("system.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try cut.write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finished(_, let kept) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
        let length = try AVAudioFile(forReading: final).length
        #expect(length == kept)
        // Everything handed to the encoder but its last packets (the ones it
        // still held, and the one dropped as possibly torn).
        #expect(length <= Int64(frames))
        #expect(length >= Int64(frames) - 4 * 1024)
        #expect(try samples(final).count == Int(length))
    }

    @Test func aTornTailIsDropped() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[2]
        let whole = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: 96_000)
        // A frame cut in half and the zeros a power cut can leave after it.
        let torn = whole.prefix(whole.count - 300) + Data(repeating: 0, count: 8_192)
        let final = dir.appendingPathComponent("system.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try torn.write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finished(_, let kept) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        // Every frame the file claims decodes.
        #expect(try samples(final).count == Int(kept))
        #expect(kept > 80_000)
    }

    // MARK: - Nothing to finish

    @Test func anEmptyLaneIsRemovedAndAnUnreadableOneKept() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)

        #expect(CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) == .missing)

        try Data().write(to: inFlight)
        #expect(CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: 0) == .empty)
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
        #expect(!FileManager.default.fileExists(atPath: final.path))

        // Bytes that are no AAC are never deleted: a later version may read them.
        try Data(repeating: 0, count: 4_096).write(to: inFlight)
        guard case .unreadable = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) else {
            Issue.record("zeros must read as unreadable")
            return
        }
        #expect(FileManager.default.fileExists(atPath: inFlight.path))
        #expect(!FileManager.default.fileExists(atPath: final.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["mic.recording.aac"])
    }
}
