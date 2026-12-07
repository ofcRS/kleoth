import Foundation

/// The frames of an ADTS AAC stream, found by their headers alone, with no
/// decoder (`CaptureLaneFile`). Each frame starts with a 7-byte header (9
/// with a CRC) holding a 12-bit sync word, the stream's profile, rate and
/// channels, and the frame's whole length.
///
/// Damage-tolerant: a frame is taken only when its header is valid, matches
/// the stream's first frame, and the length it gives lands on the next valid
/// header (or exactly on the end of the file) — so a sync pattern inside the
/// audio data, or a header with a broken length, is never taken. Bytes that
/// are not a confirmed frame (zeros a power cut left in the middle, a torn
/// write) are skipped and counted, and the scan resynchronizes on the next
/// confirmed frame. A frame whose length runs past the end of the file is the
/// one a kill cut short: counted as the torn tail, not as damage.
struct ADTSFrames: Equatable {
    struct Header: Equatable {
        /// MPEG-4 audio object type minus one (1 = AAC-LC).
        var profile: UInt8
        var sampleRateIndex: UInt8
        var channelConfiguration: UInt8
        /// 7, or 9 with a CRC.
        var headerLength: Int
        /// Header included.
        var frameLength: Int

        /// Same stream: profile, rate, channels.
        func continues(_ other: Header) -> Bool {
            profile == other.profile && sampleRateIndex == other.sampleRateIndex
                && channelConfiguration == other.channelConfiguration
        }
    }

    struct Frame: Equatable {
        /// Where the header starts.
        var offset: Int
        var headerLength: Int
        var frameLength: Int

        /// The AAC packet: the frame without its header.
        var payloadRange: Range<Int> { (offset + headerLength)..<(offset + frameLength) }
    }

    var frames: [Frame] = []
    /// Bytes neither in a confirmed frame nor in the torn tail: damage.
    var skippedBytes = 0
    /// Bytes of a last frame that runs past the end of the file.
    var tornTailBytes = 0
    /// The first confirmed frame's header: the stream's format.
    var first: Header?

    /// Reads the header at `offset`, if one is there.
    static func header(in bytes: UnsafeRawBufferPointer, at offset: Int) -> Header? {
        guard offset >= 0, offset + 7 <= bytes.count else { return nil }
        let b0 = bytes[offset], b1 = bytes[offset + 1], b2 = bytes[offset + 2]
        let b3 = bytes[offset + 3], b4 = bytes[offset + 4], b5 = bytes[offset + 5], b6 = bytes[offset + 6]
        // Sync word 0xFFF, layer 00.
        guard b0 == 0xFF, b1 & 0xF6 == 0xF0 else { return nil }
        let protectionAbsent = b1 & 0x01 == 1
        let profile = b2 >> 6
        let sampleRateIndex = (b2 >> 2) & 0x0F
        let channelConfiguration = ((b2 & 0x01) << 2) | (b3 >> 6)
        let frameLength = (Int(b3 & 0x03) << 11) | (Int(b4) << 3) | Int(b5 >> 5)
        let rawBlocks = b6 & 0x03
        let headerLength = protectionAbsent ? 7 : 9
        // 13 rates exist; channels 1–7 (0 = described elsewhere, never
        // written by Apple's encoder); one AAC packet per frame.
        guard profile != 3, sampleRateIndex < 13, (1...7).contains(channelConfiguration), rawBlocks == 0,
              frameLength > headerLength else { return nil }
        return Header(
            profile: profile, sampleRateIndex: sampleRateIndex, channelConfiguration: channelConfiguration,
            headerLength: headerLength, frameLength: frameLength
        )
    }

    /// Scans `bytes` (the whole ADTS file).
    static func scan(_ bytes: UnsafeRawBufferPointer) -> ADTSFrames {
        var result = ADTSFrames()
        let count = bytes.count
        var position = 0
        var skipStart: Int?

        func endSkip(at end: Int) {
            if let start = skipStart {
                result.skippedBytes += end - start
                skipStart = nil
            }
        }

        while position < count {
            guard let header = header(in: bytes, at: position),
                  result.first.map(header.continues) ?? true else {
                if skipStart == nil { skipStart = position }
                position += 1
                continue
            }
            let end = position + header.frameLength
            if end > count {
                if skipStart == nil {
                    // A frame the cut tore: the expected end of a kill.
                    result.tornTailBytes = count - position
                    position = count
                    break
                }
                position += 1   // while resyncing, a header near the end proves nothing
                continue
            }
            guard confirmed(header, endingAt: end, in: bytes) else {
                if skipStart == nil { skipStart = position }
                position += 1
                continue
            }
            endSkip(at: position)
            if result.first == nil { result.first = header }
            result.frames.append(Frame(offset: position, headerLength: header.headerLength, frameLength: header.frameLength))
            position = end
        }
        endSkip(at: count)
        return result
    }

    /// The frame ending at `end` is real: the file ends right there, the next
    /// frame's header starts there, or the last few bytes are the torn start
    /// of one.
    private static func confirmed(_ header: Header, endingAt end: Int, in bytes: UnsafeRawBufferPointer) -> Bool {
        if end == bytes.count { return true }
        if let next = Self.header(in: bytes, at: end) { return next.continues(header) }
        if bytes.count - end < 7 {
            // Too short for a header: the cut started the next frame here.
            return bytes[end] == 0xFF && (end + 1 >= bytes.count || bytes[end + 1] & 0xF6 == 0xF0)
        }
        return false
    }
}
