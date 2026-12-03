import Foundation

/// The last few minutes of one capture lane, as 16-bit mono samples addressed
/// by absolute position since the lane started (live-check design §3.2).
///
/// Why a ring at all: the lane files can't be read while they are written
/// (an AAC `.m4a` gets its index only when closed; probed 2026-12-03 —
/// `AVAudioFile(forReading:)` fails with 'dta?'), so a press reads the call
/// from memory instead. 16 kHz mono 16-bit = 32 kB per second: the default
/// 6-minute ring is 11.5 MB per lane.
///
/// Positions nobody wrote — before the oldest kept sample, at or past the
/// write cursor, or skipped by ``fillSilence(through:)`` — read back as zeros.
///
/// Not thread-safe: the capture's lane wrapper (`LaneTail`) takes a lock
/// around every call. The storage is allocated once, in `init`, so
/// ``append(_:)`` never allocates (it runs on the audio thread).
public final class PCMTailRing {
    public let capacity: Int
    private let storage: UnsafeMutablePointer<Int16>
    public private(set) var writeCursor: Int64 = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage = .allocate(capacity: self.capacity)
        storage.initialize(repeating: 0, count: self.capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    /// The oldest position still held.
    public var oldest: Int64 { max(0, writeCursor - Int64(capacity)) }

    /// Appends mono Float samples at the write cursor, clamped to ±1.
    public func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, samples.count > 0 else { return }
        var count = samples.count
        var source = base
        if count > capacity {
            source += count - capacity
            count = capacity
        }
        // Where the kept part lands: past what was skipped of an oversized buffer.
        var slot = Int((writeCursor + Int64(samples.count - count)) % Int64(capacity))
        var remaining = count
        while remaining > 0 {
            let run = min(remaining, capacity - slot)
            for i in 0..<run {
                let value = max(-1, min(1, source[i]))
                storage[slot + i] = Int16((value * 32767).rounded())
            }
            source += run
            remaining -= run
            slot = 0
        }
        writeCursor += Int64(samples.count)
    }

    /// Moves the write cursor forward to `position`, the skipped span silent
    /// (a microphone reopened after a device change rejoins the clock).
    public func fillSilence(through position: Int64) {
        guard position > writeCursor else { return }
        let count = Int(min(position - writeCursor, Int64(capacity)))
        var slot = Int((position - Int64(count)) % Int64(capacity))
        var remaining = count
        while remaining > 0 {
            let run = min(remaining, capacity - slot)
            (storage + slot).update(repeating: 0, count: run)
            remaining -= run
            slot = 0
        }
        writeCursor = position
    }

    /// Copies `count` samples from absolute `position` into `out` as Float;
    /// returns how many of them were held (the rest are zeros).
    @discardableResult
    public func read(from position: Int64, count: Int, into out: UnsafeMutablePointer<Float>) -> Int {
        guard count > 0 else { return 0 }
        out.update(repeating: 0, count: count)
        let from = max(position, oldest)
        let to = min(position + Int64(count), writeCursor)
        guard to > from else { return 0 }
        var slot = Int(from % Int64(capacity))
        var written = Int(from - position)
        var remaining = Int(to - from)
        let scale = Float(1) / 32767
        while remaining > 0 {
            let run = min(remaining, capacity - slot)
            for i in 0..<run { out[written + i] = Float(storage[slot + i]) * scale }
            written += run
            remaining -= run
            slot = 0
        }
        return Int(to - from)
    }
}
