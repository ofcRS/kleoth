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
        /// The `.m4a` is written from every frame that could be read, but
        /// `skippedBytes` of the in-flight file could not (damage in the
        /// middle: a power cut, a disk error). The in-flight file is KEPT as
        /// `keptAs` (`mic.recording.damaged.aac`), a name the pass never
        /// comes back to. What follows a gap plays earlier than it was
        /// recorded by the gap's length (the frames lost are not replaced).
        case finishedWithLoss(packets: Int64, frames: Int64, skippedBytes: Int64, keptAs: String)
        /// The in-flight file held no byte (the lane never got a frame):
        /// removed, and no `.m4a` written — every reader treats a missing
        /// lane as the header-only one a failed capture used to leave.
        case empty
        /// The finish failed in a way a later try may not (a read or write
        /// error, no space, the shorter `.m4a` could not be kept aside): the
        /// in-flight file is KEPT under its name, no `.m4a`, and the meeting
        /// waits for it (the next launch tries again).
        case unreadable(String)
        /// The in-flight file can never be read as this lane's AAC (no whole
        /// frame in it, or not AAC-LC): no retry would change that. Renamed to
        /// `keptAs` (`mic.recording.damaged.aac`), a name the pass never comes
        /// back to and no Transcribe waits for; no `.m4a`. The meeting goes on
        /// with the other lane and says which side is missing.
        case unusable(String, keptAs: String)
        /// No in-flight file.
        case missing

        /// The lane's `.m4a` was written.
        public var isFinished: Bool {
            switch self {
            case .finished, .finishedWithLoss: return true
            case .empty, .unreadable, .unusable, .missing: return false
            }
        }
    }

    /// What a copy came to.
    struct Copied: Equatable {
        var packets: Int64
        var frames: Int64
        /// Bytes no frame could be read from (``ADTSFrames``).
        var skippedBytes: Int64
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

        /// What the file's own bytes decide (no whole frame, not AAC-LC): no
        /// later try reads it. A Core Audio status (a write, no space, a
        /// folder it cannot write in) may pass.
        var isPermanent: Bool {
            switch self {
            case .notAAC, .noPackets: return true
            case .status: return false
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
    ///
    /// Damage in the middle (bytes no frame can be read from) is skipped and
    /// every readable frame after it kept; the in-flight file is then kept
    /// beside the result under a damaged name (hard-linked, else copied)
    /// BEFORE the rename, and the outcome says so (`finishedWithLoss`). If it
    /// cannot be kept, nothing is finished: `unreadable`, in-flight file left.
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
            var keptAs: String?
            if copied.skippedBytes > 0 {
                let taken = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                let name = UnfinishedMeeting.damagedFileName(forLane: final.lastPathComponent, taken: taken)
                let kept = dir.appendingPathComponent(name)
                if link(inFlight.path, kept.path) != 0 {
                    try fm.copyItem(at: inFlight, to: kept)
                    try MeetingAudioRepair.flushToDisk(kept)
                }
                keptAs = name
            }
            guard rename(temporary.path, final.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try? fm.removeItem(at: inFlight)
            if let keptAs {
                return .finishedWithLoss(
                    packets: copied.packets, frames: copied.frames, skippedBytes: copied.skippedBytes, keptAs: keptAs
                )
            }
            return .finished(packets: copied.packets, frames: copied.frames)
        } catch {
            try? fm.removeItem(at: temporary)
            // What the bytes themselves decide is never retried: the file is
            // renamed to a name nothing waits for (kept, never deleted), so a
            // meeting is not held by it at every launch. Anything else may
            // pass: the lane keeps its name for the next try.
            guard (error as? LaneFileError)?.isPermanent == true else { return .unreadable(error.localizedDescription) }
            let taken = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            let name = UnfinishedMeeting.damagedFileName(forLane: final.lastPathComponent, taken: taken)
            guard rename(inFlight.path, dir.appendingPathComponent(name).path) == 0 else {
                return .unreadable(error.localizedDescription)
            }
            return .unusable(error.localizedDescription, keptAs: name)
        }
    }

    /// The seconds of audio the in-flight file at `url` holds: its whole
    /// frames less the encoder's priming, at its header's rate
    /// (``ADTSFrames``, no decoder). Nil when it cannot be read or holds no
    /// frame.
    static func audioSeconds(inFlight url: URL) -> Double? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        let scan = data.withUnsafeBytes { ADTSFrames.scan($0) }
        guard let header = scan.first, !scan.frames.isEmpty,
              Int(header.sampleRateIndex) < adtsSampleRates.count else { return nil }
        let frames = max(0, Int64(scan.frames.count) * framesPerPacket - encoderPrimingFrames)
        return Double(frames) / adtsSampleRates[Int(header.sampleRateIndex)]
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

    /// Copies every AAC packet of the ADTS file `source` that can be read
    /// (``ADTSFrames``: damage skipped, the stream picked up again after it)
    /// into a new MPEG-4 file at `destination`, with its decoder cookie and a
    /// packet table that trims the encoder's priming and, given `validFrames`,
    /// the padding of the last packet.
    static func remux(adts source: URL, to destination: URL, validFrames: Int64?) throws -> Copied {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        return try data.withUnsafeBytes { bytes in
            let scan = ADTSFrames.scan(bytes)
            var frames = scan.frames
            // A lane cut by a kill may end in a frame whose bytes never all
            // reached the disk: drop the last one (21–64 ms), unless the
            // frames left would hold nothing past the encoder's priming (a
            // lane of one to three frames keeps them all).
            if validFrames == nil, Int64(frames.count - 1) * framesPerPacket > encoderPrimingFrames { frames.removeLast() }
            guard !frames.isEmpty, let header = scan.first else { throw LaneFileError.noPackets }
            // From the stream's own header, never from Apple's ADTS parser:
            // that one answers only once it has read enough bytes, and a lane
            // that opens with silence (11–13 byte frames: every real meeting's
            // system lane) gave it too few (0.7.1, design §10).
            var (format, cookie) = try streamDescription(of: header)

            var outputID: AudioFileID?
            try check(AudioFileCreateWithURL(destination as CFURL, kAudioFileM4AType, &format, .eraseFile, &outputID), "AudioFileCreateWithURL")
            guard let output = outputID else { throw LaneFileError.status("AudioFileCreateWithURL", kAudioFileUnspecifiedError) }
            var closed = false
            defer { if !closed { AudioFileClose(output) } }
            try check(AudioFileSetProperty(output, kAudioFilePropertyMagicCookieData, UInt32(cookie.count), cookie), "set cookie")

            // An ADTS frame's length field is 13 bits: every payload fits 8 KB.
            let chunk = 512
            var scratch = [UInt8](repeating: 0, count: 8_192 * chunk)
            var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: chunk)
            var copied: Int64 = 0
            var index = 0
            while index < frames.count {
                let batch = frames[index..<min(frames.count, index + chunk)]
                var byteCount = 0
                for (slot, frame) in batch.enumerated() {
                    let range = frame.payloadRange
                    scratch.withUnsafeMutableBytes { out in
                        out.baseAddress!.advanced(by: byteCount)
                            .copyMemory(from: bytes.baseAddress!.advanced(by: range.lowerBound), byteCount: range.count)
                    }
                    descriptions[slot] = AudioStreamPacketDescription(
                        mStartOffset: Int64(byteCount), mVariableFramesInPacket: 0, mDataByteSize: UInt32(range.count)
                    )
                    byteCount += range.count
                }
                var written = UInt32(batch.count)
                try check(AudioFileWritePackets(output, false, UInt32(byteCount), &descriptions, copied, &written, scratch), "write packets")
                copied += Int64(batch.count)
                index += batch.count
            }

            // A lane of one or two packets is all priming: it finishes to a
            // file with no audible frame (its length 0), like the lane of a
            // recording stopped the instant it started.
            let priming = min(encoderPrimingFrames, copied * framesPerPacket)
            let room = copied * framesPerPacket - priming
            var total = room
            // The encoder pads only the last packet: a count within it is
            // exact. Never after skipped damage (the count includes what was lost).
            if scan.skippedBytes == 0, let validFrames, validFrames > 0, validFrames <= room,
               room - validFrames < framesPerPacket * 2 {
                total = validFrames
            }
            var table = AudioFilePacketTableInfo(
                mNumberValidFrames: total,
                mPrimingFrames: Int32(priming),
                mRemainderFrames: Int32(room - total)
            )
            try check(AudioFileSetProperty(
                output, kAudioFilePropertyPacketTableInfo, UInt32(MemoryLayout<AudioFilePacketTableInfo>.size), &table
            ), "packet table")
            closed = true
            // The index is written here: its status is the file's.
            try check(AudioFileClose(output), "AudioFileClose")
            return Copied(packets: copied, frames: total, skippedBytes: Int64(scan.skippedBytes))
        }
    }

    /// ADTS's sampling frequency index (ISO/IEC 14496-3, 1.6.3.4).
    static let adtsSampleRates: [Double] = [
        96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350,
    ]

    /// The stream's format and decoder cookie, built from an ADTS header's
    /// fields alone: AAC-LC, its rate and channels, 1,024 frames a packet,
    /// and the 39-byte MPEG-4 `esds` cookie around its two-byte
    /// AudioSpecificConfig. Byte for byte what Apple's ADTS parser
    /// (`AudioFileStream`) gives once it has read enough of the stream (a
    /// test compares the two at every lane shape): it fills no bit rates and
    /// a 6,144-byte buffer size, and so does this. Only AAC-LC, the only
    /// profile the lanes are written in.
    static func streamDescription(of header: ADTSFrames.Header) throws -> (AudioStreamBasicDescription, [UInt8]) {
        // ADTS profile 1 = MPEG-4 audio object type 2, AAC-LC.
        guard header.profile == 1, Int(header.sampleRateIndex) < adtsSampleRates.count,
              (1...7).contains(header.channelConfiguration) else { throw LaneFileError.notAAC }
        let channels = header.channelConfiguration == 7 ? 8 : UInt32(header.channelConfiguration)
        let format = AudioStreamBasicDescription(
            mSampleRate: adtsSampleRates[Int(header.sampleRateIndex)],
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        // AudioSpecificConfig: object type (5 bits), frequency index (4),
        // channel configuration (4), three zero bits.
        let config = (UInt16(header.profile + 1) << 11) | (UInt16(header.sampleRateIndex) << 7)
            | (UInt16(header.channelConfiguration) << 3)
        let cookie: [UInt8] = [
            0x03, 0x80, 0x80, 0x80, 0x22,       // ES_Descriptor, 34 bytes
            0x00, 0x00, 0x00,                   // ES_ID 0, no flags
            0x04, 0x80, 0x80, 0x80, 0x14,       // DecoderConfigDescriptor, 20 bytes
            0x40,                               // MPEG-4 audio
            0x14,                               // audio stream
            0x00, 0x18, 0x00,                   // buffer size 6,144
            0x00, 0x00, 0x00, 0x00,             // max bit rate (not given)
            0x00, 0x00, 0x00, 0x00,             // average bit rate (not given)
            0x05, 0x80, 0x80, 0x80, 0x02,       // DecoderSpecificInfo, 2 bytes
            UInt8(config >> 8), UInt8(config & 0xFF),
            0x06, 0x80, 0x80, 0x80, 0x01, 0x02, // SLConfigDescriptor, predefined 2
        ]
        return (format, cookie)
    }

    private static func check(_ status: OSStatus, _ call: String) throws {
        guard status == noErr else { throw LaneFileError.status(call, status) }
    }
}
