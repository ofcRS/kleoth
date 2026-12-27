import AVFoundation
import Foundation
import KleothCore
import os

/// The last few minutes of a meeting's two lanes, in memory, for "Check that"
/// (live-check design §3.2). The lane files can't be read while they are
/// written (an AAC `.m4a` has no index until it is closed — probed
/// 2026-12-03), so the capture also hands every buffer to a ``LaneTail``:
/// averaged to mono, resampled to 16 kHz, kept as 16-bit samples.
///
/// One per recording session: `Recorder.start` creates it when the feature is
/// on, `Recorder.stop` (and every failed start) drops it. Nothing else may
/// keep a strong reference past a press's snapshot.
public final class LiveTail: @unchecked Sendable {
    public let mic: LaneTail
    public let system: LaneTail
    public let seconds: Int
    private let clock: LaneClock

    /// `seconds` of each lane are kept (the window plus a margin:
    /// `LiveCheckSettings.tailSeconds`).
    public init(seconds: Int) {
        self.seconds = max(1, seconds)
        clock = LaneClock()
        mic = LaneTail(seconds: self.seconds, clock: clock)
        system = LaneTail(seconds: self.seconds, clock: clock)
    }

    /// Where a press ends, seconds since the session began: the moment both
    /// live lanes have reached (``endOfPress(lanes:clock:)``).
    public var now: Double {
        Self.endOfPress(
            lanes: [(mic.cursorSeconds, mic.hasFed), (system.cursorSeconds, system.hasFed)],
            clock: Double(clock.position) / LiveCheckAudio.sampleRate
        )
    }

    /// A lane whose newest sample is older than this is not waited for (a
    /// dead tap, a device switch in progress).
    static let staleLaneSeconds = 2.0

    /// The newest moment every LIVE lane holds: a lane that has been fed and
    /// is no more than ``staleLaneSeconds`` behind `clock`. The lanes deliver
    /// in different sizes (the mic tap ~85 ms, the system tap ~10 ms), so the
    /// newer lane's last buffers are past the other's end; a press that ended
    /// there would commit the lagging lane's not-yet-delivered speech as sent,
    /// and the next press would drop it (its words start before `keepFrom`).
    /// No live lane: the newest cursor.
    static func endOfPress(lanes: [(cursor: Double, fed: Bool)], clock: Double) -> Double {
        let live = lanes.filter { $0.fed && $0.cursor >= clock - staleLaneSeconds }.map(\.cursor)
        return live.min() ?? lanes.map(\.cursor).max() ?? 0
    }

    /// The `livecheck` probe's way in: two lane files fed through the same
    /// feeders a recording uses, in tap-sized buffers, as fast as they
    /// decode, up to `through` seconds (nil = the whole file). Each file's
    /// first sample lands at 0 on the session clock.
    public static func replay(mic: URL?, system: URL?, seconds: Int, through: Double? = nil) throws -> LiveTail {
        let replay = try LiveTailReplay(mic: mic, system: system, seconds: seconds)
        try replay.advance(to: through)
        return replay.tail
    }

    /// Both lanes over `[from, to)` on the session clock. Positions a lane
    /// never wrote (or has already let go of) are silence.
    public func snapshot(from: Double, to: Double) -> LiveTailSnapshot {
        let rate = LiveCheckAudio.sampleRate
        let start = Int64((max(0, from) * rate).rounded(.down))
        let end = max(start, Int64((max(0, to) * rate).rounded(.down)))
        let count = Int(end - start)
        return LiveTailSnapshot(
            start: Double(start) / rate,
            mic: mic.read(from: start, count: count),
            system: system.read(from: start, count: count)
        )
    }
}

/// Two lane files fed into a tail as a simulated clock advances (the
/// `livecheck` probe), through the same feeders a recording uses, in
/// tap-sized buffers: a ring shorter than the files lets go of old audio as
/// the app's does. Each file's first sample lands at 0 on the session clock.
public final class LiveTailReplay {
    public let tail: LiveTail
    private var inputs: [(file: AVAudioFile, feeder: LaneTailFeeder, buffer: AVAudioPCMBuffer)] = []

    public init(mic: URL?, system: URL?, seconds: Int) throws {
        tail = LiveTail(seconds: seconds)
        // Every feeder before any feeding: each moves its lane up to the clock.
        for (url, lane) in [(mic, tail.mic), (system, tail.system)] {
            guard let url else { continue }
            let file = try AVAudioFile(forReading: url)
            guard let feeder = lane.makeFeeder(for: file.processingFormat, bufferSize: 4096) else {
                throw ChannelAudio.AudioError.formatUnavailable
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
                throw ChannelAudio.AudioError.bufferAllocationFailed
            }
            inputs.append((file, feeder, buffer))
        }
    }

    /// Feeds both files up to `moment` seconds (nil = their ends), the lane
    /// that is behind first, so neither waits on the other's decoding: the
    /// lanes are placed on host time, and one fed only after the other's
    /// whole file would be padded with silence for that decode time (more
    /// than a second on a long file) and shifted later.
    public func advance(to moment: Double?) throws {
        let limits = inputs.map { input in
            min(moment.map { AVAudioFramePosition($0 * input.file.processingFormat.sampleRate) } ?? input.file.length, input.file.length)
        }
        var done = Set<Int>()
        while true {
            let open = inputs.indices.filter { !done.contains($0) && inputs[$0].file.framePosition < limits[$0] }
            guard let next = open.min(by: { position(of: $0) < position(of: $1) }) else { return }
            let (file, feeder, buffer) = inputs[next]
            let frames = AVAudioFrameCount(min(4096, limits[next] - file.framePosition))
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0 else {
                done.insert(next)
                continue
            }
            feeder.feed(buffer)
        }
    }

    private func position(of index: Int) -> Double {
        let file = inputs[index].file
        return Double(file.framePosition) / file.processingFormat.sampleRate
    }
}

/// Two lanes' samples over one span.
public struct LiveTailSnapshot: Sendable {
    /// Seconds since the session began at the first sample.
    public let start: Double
    public let mic: [Float]
    public let system: [Float]
    public var sampleRate: Double { LiveCheckAudio.sampleRate }
    public var duration: Double { Double(max(mic.count, system.count)) / sampleRate }

    public init(start: Double, mic: [Float], system: [Float]) {
        self.start = start
        self.mic = mic
        self.system = system
    }
}

/// The session clock both lanes are placed on: host time since the tail was
/// made, read on the audio thread without a message send.
final class LaneClock: @unchecked Sendable {
    private let startTicks = mach_absolute_time()

    /// The sample (16 kHz) at host second `moment`.
    func position(at moment: Double) -> Int64 {
        Int64(((moment - AVAudioTime.seconds(forHostTime: startTicks)) * LiveCheckAudio.sampleRate).rounded())
    }

    private let samplesPerTick: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        // ticks → ns → seconds → 16 kHz samples
        samplesPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9 * LiveCheckAudio.sampleRate
    }

    /// Samples at 16 kHz since the tail was made.
    var position: Int64 {
        Int64(Double(mach_absolute_time() &- startTicks) * samplesPerTick)
    }
}

/// One lane's ring behind a lock. The audio thread appends a few hundred
/// samples per buffer; a press reads in one-second chunks, so neither ever
/// holds the lock for more than a short copy.
public final class LaneTail: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let ring: PCMTailRing
    private let clock: LaneClock

    /// A lane this far behind the clock (a stall, a device switch) is moved
    /// up to it with silence, so its words stay at their time.
    static let maximumLagSamples: Int64 = Int64(LiveCheckAudio.sampleRate)

    init(seconds: Int, clock: LaneClock) {
        ring = PCMTailRing(capacity: seconds * Int(LiveCheckAudio.sampleRate))
        self.clock = clock
    }

    /// Written under `lock`.
    private var fed = false

    var cursorSeconds: Double {
        Double(lock.withLockUnchecked { ring.writeCursor }) / LiveCheckAudio.sampleRate
    }

    /// Some capture has appended audio (a lane with no tap never has).
    var hasFed: Bool {
        lock.withLockUnchecked { fed }
    }

    /// Appends 16 kHz mono samples. Audio thread: no allocation, one short lock.
    /// - Parameter followsClock: false for a capture that places its audio
    ///   itself (``moveUp(to:ifBehind:)``): its blocks may come seconds late,
    ///   after a long hole was filled, and still belong where they were heard.
    func append(_ samples: UnsafePointer<Float>, count: Int, followsClock: Bool = true) {
        guard count > 0 else { return }
        let expected = clock.position
        lock.withLockUnchecked {
            if followsClock, ring.writeCursor + Int64(count) < expected - Self.maximumLagSamples {
                ring.fillSilence(through: expected - Int64(count))
            }
            ring.append(UnsafeBufferPointer(start: samples, count: count))
            fed = true
        }
    }

    /// Moves the lane up to the clock (a tap installed late, or reinstalled
    /// after a device change). Control thread.
    func catchUp() {
        let expected = clock.position
        lock.withLockUnchecked { ring.fillSilence(through: expected) }
    }

    /// Moves the lane up to host second `moment`, where its next audio began
    /// (`LaneRecording`, before the first audio and after a hole), if it is more
    /// than `slack` seconds behind. Audio thread.
    func moveUp(to moment: Double, ifBehind slack: Double = 0) {
        let position = clock.position(at: moment)
        lock.withLockUnchecked {
            if position - ring.writeCursor > Int64(slack * LiveCheckAudio.sampleRate) { ring.fillSilence(through: position) }
        }
    }

    /// `count` samples from `position` (zeros where nothing is held), copied
    /// a second at a time.
    func read(from position: Int64, count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        let chunk = Int(LiveCheckAudio.sampleRate)
        out.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < count {
                let run = min(chunk, count - offset)
                lock.withLockUnchecked {
                    _ = ring.read(from: position + Int64(offset), count: run, into: base + offset)
                }
                offset += run
            }
        }
        return out
    }

    /// A feeder for buffers in `format` (the tap's), or nil when the format
    /// can't be converted (the lane then simply stays silent). Moves the lane
    /// up to the clock first, unless its capture does it (``moveUp(to:ifBehind:)``). Control thread.
    func makeFeeder(for format: AVAudioFormat, bufferSize: AVAudioFrameCount, catchUp: Bool = true) -> LaneTailFeeder? {
        if catchUp { self.catchUp() }
        return LaneTailFeeder(lane: self, source: format, bufferSize: bufferSize, followsClock: catchUp)
    }
}

/// Turns one tap's buffers into 16 kHz mono for a ``LaneTail``, on the audio
/// thread — the ``TapWriter`` pattern: the channels are AVERAGED first
/// (``MonoDownmix``; `AVAudioConverter` turns a discrete layout into silence
/// and keeps only the left of a stereo one), then only a mono rate change is
/// left to the converter. The mix and the conversion write into buffers
/// allocated up front; a feed that converts still allocates a little per
/// buffer, as `TapWriter.write` does: the one-shot holder and the converter's
/// input block (a few dozen bytes, freed in the same callback).
///
/// `@unchecked Sendable`: only the one audio thread touches it between the
/// tap's install and its removal.
final class LaneTailFeeder: @unchecked Sendable {
    private let lane: LaneTail
    private let followsClock: Bool
    private let downmix: MonoDownmix?
    private let converter: AVAudioConverter?
    private let scratch: AVAudioPCMBuffer?

    init?(lane: LaneTail, source: AVAudioFormat, bufferSize: AVAudioFrameCount, followsClock: Bool = true) {
        self.lane = lane
        self.followsClock = followsClock
        var feed = source
        if source.channelCount > 1 {
            guard let mix = MonoDownmix(source: source, bufferSize: bufferSize) else { return nil }
            downmix = mix
            feed = mix.format
        } else {
            downmix = nil
        }
        guard let target = AudioFormat.pcmFloat32(sampleRate: LiveCheckAudio.sampleRate, channels: 1) else { return nil }
        if TapWriter.matches(feed, target) {
            converter = nil
            scratch = nil
            return
        }
        guard let converter = AVAudioConverter(from: feed, to: target) else { return nil }
        let ratio = target.sampleRate / max(feed.sampleRate, 1)
        let capacity = AVAudioFrameCount((Double(bufferSize) * 4 * ratio).rounded(.up)) + 1024
        guard let scratch = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        self.converter = converter
        self.scratch = scratch
    }

    private final class OneBuffer: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }

    /// One tap buffer. Never throws: a buffer that won't convert is dropped
    /// (the lane falls behind and is moved up to the clock at the next one).
    func feed(_ tapBuffer: AVAudioPCMBuffer) {
        var buffer = tapBuffer
        if let downmix {
            guard let mono = downmix.mix(tapBuffer), mono.frameLength > 0 else { return }
            buffer = mono
        }
        guard let converter, let scratch else {
            if let samples = buffer.floatChannelData?[0] { lane.append(samples, count: Int(buffer.frameLength), followsClock: followsClock) }
            return
        }
        // Drained synchronously inside `convert`, on this thread. The holder
        // and the block are this feed's only heap allocations (see the type).
        let source = OneBuffer(buffer)
        var error: NSError?
        scratch.frameLength = 0
        let status = converter.convert(to: scratch, error: &error) { _, outStatus in
            guard let next = source.take() else {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return next
        }
        guard error == nil, status != .error, scratch.frameLength > 0, let samples = scratch.floatChannelData?[0] else { return }
        lane.append(samples, count: Int(scratch.frameLength), followsClock: followsClock)
    }
}
