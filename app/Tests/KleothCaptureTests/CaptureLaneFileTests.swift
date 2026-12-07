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
        // What History tells apart from a whole file (a recording interrupted
        // before 0.7.1), on the encoder's real output.
        #expect(MPEG4Index.state(of: copy) == .missing)
        let whole = dir.appendingPathComponent("whole.m4a")
        do { try writeTone(try openLane(whole, shape), shape, frames: 16_000) }
        #expect(MPEG4Index.state(of: whole) == .complete)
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

    @Test func aFrameTornByACutIsDroppedWithoutCallingItDamage() throws {
        // A kill mid-write: the file ends inside a frame.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[2]
        let whole = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: 96_000)
        let final = dir.appendingPathComponent("system.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try whole.prefix(whole.count - 300).write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finished(_, let kept) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(try samples(final).count == Int(kept))
        #expect(kept > 80_000)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["open.aac", "system.m4a"])
    }

    @Test func zerosAfterATornFrameAreDamageAndTheSourceIsKept() throws {
        // A power cut: a frame cut in half and zeros after it.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[2]
        let whole = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: 96_000)
        let torn = whole.prefix(whole.count - 300) + Data(repeating: 0, count: 8_192)
        let final = dir.appendingPathComponent("system.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try torn.write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finishedWithLoss(_, let kept, let skipped, let keptAs) = outcome else {
            Issue.record("expected the lane finished with loss, got \(outcome)")
            return
        }
        #expect(skipped >= 8_192)
        #expect(try samples(final).count == Int(kept))
        #expect(kept > 80_000)
        #expect(keptAs == "system.recording.damaged.aac")
        #expect(try Data(contentsOf: dir.appendingPathComponent(keptAs)) == torn)
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
    }

    // MARK: - Silence (0.7.1: real lanes that opened with silence never finished)

    /// Writes `frames` of digital silence (every sample 0.0) in tap-sized
    /// buffers. The encoder turns each packet of it into a 4–6 byte AAC
    /// packet: 11–13 byte ADTS frames.
    private func writeSilence(_ file: AVAudioFile, _ shape: Shape, frames total: Int) throws {
        let format = file.processingFormat
        var written = 0
        while written < total {
            let count = min(4096, total - written)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let planes = try #require(buffer.floatChannelData)
            let planeCount = shape.interleaved ? 1 : shape.channels
            let perPlane = shape.interleaved ? count * shape.channels : count
            for plane in 0..<planeCount { planes[plane].update(repeating: 0, count: perPlane) }
            try file.write(from: buffer)
            written += count
        }
    }

    /// Apple's ADTS parser's answer for the whole file: what the finish used
    /// until 0.7.1, fed only the first eight frames.
    private func parsed(_ data: Data) throws -> (AudioStreamBasicDescription, [UInt8]) {
        var streamID: AudioFileStreamID?
        #expect(AudioFileStreamOpen(nil, { _, _, _, _ in }, { _, _, _, _, _ in }, kAudioFileAAC_ADTSType, &streamID) == noErr)
        let stream = try #require(streamID)
        defer { AudioFileStreamClose(stream) }
        let parsed = data.withUnsafeBytes { AudioFileStreamParseBytes(stream, UInt32($0.count), $0.baseAddress!, []) }
        #expect(parsed == noErr)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        #expect(AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &format) == noErr)
        var cookieSize: UInt32 = 0
        var writable: DarwinBoolean = false
        #expect(AudioFileStreamGetPropertyInfo(stream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, &writable) == noErr)
        var cookie = [UInt8](repeating: 0, count: Int(cookieSize))
        #expect(AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, &cookie) == noErr)
        return (format, cookie)
    }

    @Test(arguments: shapes)
    func theFormatAndCookieFromTheHeaderAreThoseApplesParserGives(_ shape: Shape) throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        for silent in [false, true] {
            let url = dir.appendingPathComponent("lane-\(silent).aac")
            do {
                let file = try openLane(url, shape)
                if silent {
                    try writeSilence(file, shape, frames: Int(shape.rate * 3))
                } else {
                    try writeTone(file, shape, frames: Int(shape.rate * 3))
                }
            }
            let data = try Data(contentsOf: url)
            let header = try #require(data.withUnsafeBytes { ADTSFrames.scan($0) }.first)
            let (format, cookie) = try CaptureLaneFile.streamDescription(of: header)
            let (apple, appleCookie) = try parsed(data)

            #expect(cookie == appleCookie)
            #expect(cookie.count == 39)
            #expect(format.mSampleRate == apple.mSampleRate && format.mSampleRate == shape.rate)
            #expect(format.mFormatID == apple.mFormatID)
            #expect(format.mFormatFlags == apple.mFormatFlags)
            #expect(format.mBytesPerPacket == apple.mBytesPerPacket)
            #expect(format.mFramesPerPacket == apple.mFramesPerPacket)
            #expect(format.mBytesPerFrame == apple.mBytesPerFrame)
            #expect(format.mChannelsPerFrame == apple.mChannelsPerFrame && Int(format.mChannelsPerFrame) == shape.channels)
            #expect(format.mBitsPerChannel == apple.mBitsPerChannel)
        }
    }

    @Test(arguments: shapes)
    func aLaneThatOpensWithSilenceIsFinishedLikeADirectWrite(_ shape: Shape) throws {
        // What a real meeting looks like: nobody speaks in its first seconds,
        // and the system lane hears nothing until the call starts. The tests
        // before only ever wrote a tone from the first sample, so every lane
        // they finished opened with big frames.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let silent = Int(shape.rate * 5)
        let sound = Int(shape.rate * 2) + 333
        let direct = dir.appendingPathComponent("direct.m4a")
        do {
            let file = try openLane(direct, shape)
            try writeSilence(file, shape, frames: silent)
            try writeTone(file, shape, frames: sound, from: silent)
        }
        let final = dir.appendingPathComponent("system.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        do {
            let file = try openLane(inFlight, shape)
            try writeSilence(file, shape, frames: silent)
            try writeTone(file, shape, frames: sound, from: silent)
        }
        let opening = try Data(contentsOf: inFlight).withUnsafeBytes { ADTSFrames.scan($0) }.frames.prefix(32)
        #expect(opening.allSatisfy { $0.frameLength <= 16 }, "the lane must open with tiny frames")

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: Int64(silent + sound))

        guard case .finished(_, let frames) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(frames == Int64(silent + sound))
        #expect(try samples(final) == samples(direct))
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
    }

    @Test(arguments: shapes)
    func aLaneOfNothingButSilenceIsFinished(_ shape: Shape) throws {
        // A microphone muted for the whole meeting, a call with no sound; cut
        // by a kill (no frame count).
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = Int(shape.rate * 30)
        let file = try openLane(dir.appendingPathComponent("open.aac"), shape)
        let cut = try withExtendedLifetime(file) {
            try writeSilence(file, shape, frames: frames)
            return try Data(contentsOf: dir.appendingPathComponent("open.aac"))
        }
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try cut.write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finished(_, let kept) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        // Every frame on the disk but the last (a cut lane's), priming trimmed.
        // (The writer still held some: tiny frames fill its buffer slowly.)
        let onDisk = Int64(cut.withUnsafeBytes { ADTSFrames.scan($0) }.frames.count)
        #expect(kept == (onDisk - 1) * 1024 - CaptureLaneFile.encoderPrimingFrames)
        #expect(kept > 0 && kept <= Int64(frames))
        let decoded = try samples(final)
        #expect(decoded.count == Int(kept))
        #expect(decoded.allSatisfy { $0 == 0 })
    }

    @Test(arguments: [1, 2, 3])
    func aLaneOfOnlyAFewFramesIsFinished(_ count: Int) throws {
        // A recording stopped (or killed) a moment after it started. The
        // encoder's priming (2,112 frames) fills the first two packets: one or
        // two frames finish to a file with no audible frame, three to 960.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[0]
        let whole = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: 48_000)
        let frames = whole.withUnsafeBytes { ADTSFrames.scan($0) }.frames
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try whole.prefix(frames[count - 1].offset + frames[count - 1].frameLength).write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finished(let packets, let kept) = outcome else {
            Issue.record("expected the lane finished, got \(outcome)")
            return
        }
        #expect(packets == Int64(count))
        #expect(kept == max(0, Int64(count) * 1024 - CaptureLaneFile.encoderPrimingFrames))
        #expect(try AVAudioFile(forReading: final).length == kept)
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
    }

    // MARK: - Damage in the middle

    /// A minute-long lane with `zeros` bytes overwritten by zeros at its
    /// middle (a power cut, a disk error), as a kill leaves it.
    private func damagedInTheMiddle(_ shape: Shape, in dir: URL, zeros: Int) throws -> (Data, Int) {
        let frames = Int(shape.rate * 60)
        var data = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: frames)
        let middle = data.count / 2
        data.replaceSubrange(middle..<(middle + zeros), with: Data(repeating: 0, count: zeros))
        return (data, frames)
    }

    @Test(arguments: shapes)
    func damageInTheMiddleKeepsEverythingAfterItAndTheSource(_ shape: Shape) throws {
        // The review's probe: 4 KB of zeros in the middle of a 60 s lane kept
        // 31.4 s and deleted the source.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (damaged, frames) = try damagedInTheMiddle(shape, in: dir, zeros: 4_096)
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        try damaged.write(to: inFlight)

        let outcome = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil)

        guard case .finishedWithLoss(_, let kept, let skipped, let keptAs) = outcome else {
            Issue.record("expected the lane finished with loss, got \(outcome)")
            return
        }
        let seconds = Double(kept) / shape.rate
        // Only the damaged span (and the frames it touched) is missing.
        #expect(seconds > 60 - 3, "kept \(seconds) s of 60")
        #expect(kept < Int64(frames))
        #expect(skipped >= 4_096 && skipped < 4_096 + 2 * 8_192)
        #expect(try samples(final).count == Int(kept))
        // The source stays, under a name the pass never comes back to.
        #expect(keptAs == "mic.recording.damaged.aac")
        #expect(try Data(contentsOf: dir.appendingPathComponent(keptAs)) == damaged)
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
        #expect(!UnfinishedMeetingRecovery.isCandidate(dir))
        // A second finish of a lane already kept damaged takes the next name.
        try damaged.write(to: inFlight)
        guard case .finishedWithLoss(_, _, _, let second) =
                CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) else {
            Issue.record("expected a second damaged finish")
            return
        }
        #expect(second == "mic.recording.damaged-2.aac")
    }

    @Test func aSyncPatternInsideTheDamageIsNeverTakenForAFrame() throws {
        // Junk that starts with a header of the stream's own format (sync,
        // profile, rate, channels) whose length lands on more junk: the scan
        // must pick the stream up again at the real next frame, not there.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[0]
        let clean = try cutWhileOpen(shape, url: dir.appendingPathComponent("open.aac"), frames: 64_000)
        let cleanScan = clean.withUnsafeBytes { ADTSFrames.scan($0) }
        #expect(cleanScan.skippedBytes == 0)
        #expect(cleanScan.tornTailBytes == 0)
        let frames = cleanScan.frames
        #expect(frames.count > 40)
        let split = frames[frames.count / 2].offset
        // A fake header: the real first header's bytes with a length of 200.
        var fake = [UInt8](clean[frames[0].offset..<(frames[0].offset + 7)])
        let length = 200
        fake[3] = (fake[3] & 0xFC) | UInt8((length >> 11) & 0x03)
        fake[4] = UInt8((length >> 3) & 0xFF)
        fake[5] = (fake[5] & 0x1F) | UInt8((length & 0x07) << 5)
        var junk = fake + [UInt8](repeating: 0x3C, count: 593)
        junk[length] = 0x11   // where the fake length lands: no header
        let damaged = clean.prefix(split) + Data(junk) + clean.suffix(from: split)
        #expect(damaged.withUnsafeBytes { ADTSFrames.header(in: $0, at: split) } != nil)

        let scan = damaged.withUnsafeBytes { ADTSFrames.scan($0) }

        #expect(scan.frames.count == frames.count)
        #expect(scan.skippedBytes == junk.count)
        let payloads = { (data: Data, list: [ADTSFrames.Frame]) in list.map { data[$0.payloadRange] } }
        #expect(payloads(damaged, scan.frames) == payloads(clean, frames))
    }

    // MARK: - Nothing to finish

    @Test func anEmptyLaneIsRemovedAndOneWithNoFrameKeptUnderTheDamagedName() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)

        #expect(CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) == .missing)

        try Data().write(to: inFlight)
        #expect(CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: 0) == .empty)
        #expect(!FileManager.default.fileExists(atPath: inFlight.path))
        #expect(!FileManager.default.fileExists(atPath: final.path))

        // Bytes with no frame in them: no later try reads them, so they are
        // kept under a name nothing waits for — never deleted (a later
        // version may read what this one cannot).
        let zeros = Data(repeating: 0, count: 4_096)
        try zeros.write(to: inFlight)
        guard case .unusable(_, let keptAs) = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) else {
            Issue.record("zeros must read as unusable")
            return
        }
        #expect(keptAs == "mic.recording.damaged.aac")
        #expect(!FileManager.default.fileExists(atPath: final.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["mic.recording.damaged.aac"])
        #expect(try Data(contentsOf: dir.appendingPathComponent(keptAs)) == zeros)
    }

    @Test func aLaneThatIsNotAACLCIsKeptUnderTheDamagedName() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let shape = Self.shapes[0]
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        do {
            let file = try openLane(inFlight, shape)
            try writeTone(file, shape, frames: Int(shape.rate * 2))
        }
        // The same frames marked AAC Main (profile 0) in every header.
        var data = try Data(contentsOf: inFlight)
        let offsets = data.withUnsafeBytes { ADTSFrames.scan($0) }.frames.map(\.offset)
        #expect(offsets.count > 10)
        for offset in offsets { data[offset + 2] &= 0x3F }
        try data.write(to: inFlight)

        guard case .unusable(_, let keptAs) = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) else {
            Issue.record("a lane not in AAC-LC must read as unusable")
            return
        }
        #expect(keptAs == "mic.recording.damaged.aac")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [keptAs])
        #expect(try Data(contentsOf: dir.appendingPathComponent(keptAs)) == data)
    }

    @Test func aFinishThatCannotWriteKeepsTheLaneForAnotherTry() throws {
        // A folder it cannot write in (as a full disk or an I/O error): a
        // later try may work, so the lane keeps its in-flight name.
        let dir = try scratch()
        let shape = Self.shapes[0]
        let final = dir.appendingPathComponent("mic.m4a")
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        do {
            let file = try openLane(inFlight, shape)
            try writeTone(file, shape, frames: Int(shape.rate * 2))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        guard case .unreadable = CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: nil) else {
            Issue.record("a finish that cannot write must leave the lane for another try")
            return
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["mic.recording.aac"])
    }
}
