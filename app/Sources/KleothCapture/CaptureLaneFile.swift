import Foundation
import AudioToolbox
import KleothCore

/// One meeting lane's file: ADTS AAC while it records, the `.m4a` every
/// reader opens once it is finished (`UnfinishedMeeting`,
/// docs/plans/2026-12-07-unfinished-meetings.md).
///
/// Why ADTS: an `.m4a` keeps the index of its AAC packets (`moov`) at the
/// end, written when the file is closed. A lane cut before that — a quit that
/// never stopped the recorder (0.7.0), a crash, a kill, a power cut — holds
/// every packet and cannot be opened: raw AAC packets carry no length, and
/// finding where one ends takes a decoder's bitstream walk. ADTS puts a
/// seven-byte header with the length in front of every packet, so a lane cut
/// anywhere reads up to its last whole frame (probed: a `kill -9` mid-write
/// left every frame the encoder had handed out readable, at 16, 44.1 and
/// 48 kHz). `AVAudioFile` writes it from the `.aac` extension; the encoder and
/// its settings are the `.m4a`'s.
///
/// Finishing is a packet copy, no re-encode: the same packets into an MPEG-4
/// file, with the priming and the end trimmed by the packet table exactly as
/// a direct `.m4a` write records them — so a finished lane decodes to the
/// same samples, frame for frame, as before (tests compare the two). An hour
/// of a lane copies in about a second.
///
/// File work only, safe off the main actor.
public enum CaptureLaneFile {
    /// Frames Apple's AAC-LC encoder puts in front of every stream (Technical
    /// Note TN2258, "AAC Audio — Encoder Delay and Synchronization"); a direct
    /// `.m4a` write records the same in its packet table at every rate the
    /// lanes run at (a test checks it).
    static let encoderPrimingFrames: Int64 = 2112
    static let framesPerPacket: Int64 = 1024

    /// The finished file is written beside the lane under this prefix
    /// (hidden), then renamed over `mic.m4a` / `system.m4a`.
    static let temporaryPrefix = ".lane-finish-"

    public enum Outcome: Sendable, Equatable {
        /// The `.m4a` is written and the in-flight file removed.
        case finished(packets: Int64, frames: Int64)
        /// The in-flight file held no byte (the lane never got a frame):
        /// removed, and no `.m4a` written — every reader treats a missing
        /// lane as the header-only one a failed capture used to leave.
        case empty
        /// The in-flight file could not be read as AAC: KEPT, never deleted
        /// (a later version may read what this one cannot); no `.m4a`.
        case unreadable(String)
        /// No in-flight file.
        case missing
    }

    public enum LaneFileError: Error, LocalizedError, Equatable {
        case status(String, OSStatus)
        case notAAC
        case noPackets

        public var errorDescription: String? {
            switch self {
            case let .status(call, status): return "\(call) failed (\(status))"
            case .notAAC: return "not an AAC stream"
            case .noPackets: return "no AAC frame in the file"
            }
        }
    }

    /// Where the lane whose finished file is `final` (`…/mic.m4a`) is written
    /// while it records (`…/mic.recording.aac`).
    public static func inFlightURL(forLane final: URL) -> URL {
        final.deletingLastPathComponent()
            .appendingPathComponent(UnfinishedMeeting.inFlightFileName(forLane: final.lastPathComponent))
    }

    /// Finishes a lane: packet-copies `inFlight` into `final` — written
    /// beside it, flushed to the disk, renamed over it — then removes
    /// `inFlight`. Crash-safe at every step: until the rename, the in-flight
    /// file is the lane; after it, the `.m4a` is (the launch pass removes an
    /// in-flight file whose `.m4a` reads).
    ///
    /// `validFrames`: the frames the capture handed the encoder, for an exact
    /// end (what a direct write records). Nil for a lane cut by a kill or a
    /// crash: its last frame is dropped (it may be torn: a power cut can
    /// leave zeros after a half-written frame) and nothing more is trimmed. A
    /// count the packets cannot hold (a write that failed half way) trims
    /// nothing either.
    public static func finish(inFlight: URL, final: URL, validFrames: Int64?) -> Outcome {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: inFlight.path) else { return .missing }
        if (attributes[.size] as? NSNumber)?.int64Value == 0 {
            try? fm.removeItem(at: inFlight)
            return .empty
        }
        let dir = final.deletingLastPathComponent()
        let stem = (final.lastPathComponent as NSString).deletingPathExtension
        removeTemporaryFiles(in: dir, stem: stem)
        let temporary = dir.appendingPathComponent("\(temporaryPrefix)\(stem)-\(UUID().uuidString).m4a")
        do {
            let copied = try remux(adts: inFlight, to: temporary, validFrames: validFrames)
            try MeetingAudioRepair.flushToDisk(temporary)
            guard rename(temporary.path, final.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try? fm.removeItem(at: inFlight)
            return .finished(packets: copied.packets, frames: copied.frames)
        } catch {
            try? fm.removeItem(at: temporary)
            return .unreadable(error.localizedDescription)
        }
    }

    /// Removes finishes a crash or a kill left behind for the lane `stem`
    /// (`mic`), or for every lane when nil.
    static func removeTemporaryFiles(in dir: URL, stem: String? = nil) {
        let prefix = temporaryPrefix + (stem.map { "\($0)-" } ?? "")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where name.hasPrefix(prefix) && name.hasSuffix(".m4a") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    // MARK: - The copy

    /// Copies every AAC packet of the ADTS file `source` into a new MPEG-4
    /// file at `destination`, with its decoder cookie and a packet table that
    /// trims the encoder's priming and, given `validFrames`, the padding of
    /// the last packet. Returns the packets copied and the frames the file
    /// now holds.
    static func remux(adts source: URL, to destination: URL, validFrames: Int64?) throws -> (packets: Int64, frames: Int64) {
        var inputID: AudioFileID?
        try check(AudioFileOpenURL(source as CFURL, .readPermission, kAudioFileAAC_ADTSType, &inputID), "AudioFileOpenURL")
        guard let input = inputID else { throw LaneFileError.notAAC }
        defer { AudioFileClose(input) }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioFileGetProperty(input, kAudioFilePropertyDataFormat, &size, &format), "data format")
        guard format.mFormatID == kAudioFormatMPEG4AAC, Int64(format.mFramesPerPacket) == framesPerPacket,
              format.mSampleRate > 0, format.mChannelsPerFrame > 0 else { throw LaneFileError.notAAC }

        var available: Int64 = 0
        size = UInt32(MemoryLayout<Int64>.size)
        try check(AudioFileGetProperty(input, kAudioFilePropertyAudioDataPacketCount, &size, &available), "packet count")
        // A lane cut by a kill may end in a torn frame: drop the last one
        // (21–64 ms), unless it is the only one.
        let wanted = validFrames == nil && available > 1 ? available - 1 : available
        guard wanted > 0 else { throw LaneFileError.noPackets }

        var cookieSize: UInt32 = 0
        var cookie: [UInt8] = []
        if AudioFileGetPropertyInfo(input, kAudioFilePropertyMagicCookieData, &cookieSize, nil) == noErr, cookieSize > 0 {
            cookie = [UInt8](repeating: 0, count: Int(cookieSize))
            try check(AudioFileGetProperty(input, kAudioFilePropertyMagicCookieData, &cookieSize, &cookie), "cookie")
        }
        guard !cookie.isEmpty else { throw LaneFileError.notAAC }

        var maximumPacket: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileGetProperty(input, kAudioFilePropertyMaximumPacketSize, &size, &maximumPacket) != noErr || maximumPacket == 0 {
            maximumPacket = 8_192   // an ADTS frame's length field is 13 bits
        }

        var outputID: AudioFileID?
        try check(AudioFileCreateWithURL(destination as CFURL, kAudioFileM4AType, &format, .eraseFile, &outputID), "AudioFileCreateWithURL")
        guard let output = outputID else { throw LaneFileError.notAAC }
        var closed = false
        defer { if !closed { AudioFileClose(output) } }
        try check(AudioFileSetProperty(output, kAudioFilePropertyMagicCookieData, cookieSize, cookie), "set cookie")

        let chunk: UInt32 = 512
        var bytes = [UInt8](repeating: 0, count: Int(maximumPacket) * Int(chunk))
        var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: Int(chunk))
        var copied: Int64 = 0
        while copied < wanted {
            var count = UInt32(min(Int64(chunk), wanted - copied))
            var byteCount = UInt32(bytes.count)
            let status = AudioFileReadPacketData(input, false, &byteCount, &descriptions, copied, &count, &bytes)
            if status != noErr && status != kAudioFileEndOfFileError {
                // A frame the parser cannot read past: keep what came before it.
                if copied == 0 { try check(status, "read packets") }
                break
            }
            guard count > 0 else { break }
            var written = count
            try check(AudioFileWritePackets(output, false, byteCount, &descriptions, copied, &written, bytes), "write packets")
            copied += Int64(count)
        }
        guard copied > 0 else { throw LaneFileError.noPackets }

        let room = copied * framesPerPacket - encoderPrimingFrames
        guard room > 0 else { throw LaneFileError.noPackets }
        var frames = room
        // The encoder pads only the last packet: a count within it is exact.
        if let validFrames, validFrames > 0, validFrames <= room, room - validFrames < framesPerPacket * 2 {
            frames = validFrames
        }
        var table = AudioFilePacketTableInfo(
            mNumberValidFrames: frames,
            mPrimingFrames: Int32(encoderPrimingFrames),
            mRemainderFrames: Int32(room - frames)
        )
        try check(AudioFileSetProperty(
            output, kAudioFilePropertyPacketTableInfo, UInt32(MemoryLayout<AudioFilePacketTableInfo>.size), &table
        ), "packet table")
        closed = true
        // The index is written here: its status is the file's.
        try check(AudioFileClose(output), "AudioFileClose")
        return (copied, frames)
    }

    private static func check(_ status: OSStatus, _ call: String) throws {
        guard status == noErr else { throw LaneFileError.status(call, status) }
    }
}
