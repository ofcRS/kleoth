import Foundation

/// Whether an MPEG-4 file (`.m4a`) has its index. An `.m4a` is written as
/// `ftyp`, then the audio (`mdat`), and its index (`moov`) only when it is
/// closed: one cut before that — a quit, crash or kill while 0.7.0 or earlier
/// recorded — holds the audio and cannot be opened by any Apple framework.
/// Reads the top-level box headers only (a few bytes each), never the audio.
public enum MPEG4Index {
    public enum State: Sendable, Equatable {
        /// `moov` is there.
        case complete
        /// An MPEG-4 file (`ftyp` first) with no `moov`: cut before its close.
        case missing
        /// Not an MPEG-4 file, or none at all.
        case notMPEG4
    }

    /// The state of the file at `url`.
    public static func state(of url: URL) -> State {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .notMPEG4 }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        return state(size: size) { offset, count in
            guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
            return try? handle.read(upToCount: count)
        }
    }

    /// The same over any byte source: `read(offset, count)` returns up to
    /// `count` bytes at `offset` (tests pass bytes in memory).
    public static func state(size: UInt64, read: (UInt64, Int) -> Data?) -> State {
        var offset: UInt64 = 0
        var sawTypeBox = false
        while offset + 8 <= size {
            guard let header = read(offset, 16), header.count >= 8 else { break }
            let bytes = [UInt8](header)
            let size32 = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let type = String(decoding: bytes[4..<8], as: UTF8.self)
            if offset == 0 {
                guard type == "ftyp" else { return .notMPEG4 }
                sawTypeBox = true
            }
            if type == "moov" { return .complete }
            var length = size32
            if size32 == 1 {
                // A 64-bit size follows the type.
                guard bytes.count >= 16 else { break }
                length = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            } else if size32 == 0 {
                break   // the box runs to the end of the file
            }
            guard length >= 8 else { break }
            let (next, overflow) = offset.addingReportingOverflow(length)
            guard !overflow else { break }
            offset = next
        }
        return sawTypeBox ? .missing : .notMPEG4
    }
}
