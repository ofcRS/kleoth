import AVFoundation
import Foundation
import os

/// One meeting lane's file on the session's time line: frame 0 is the anchor
/// both lanes share, and whatever a lane missed (its device came late, was
/// changed, stood still) is silence of the same length. So the lanes line up
/// by themselves, in the finished files as in one cut by a crash
/// (docs/plans/2026-12-27-recording-microphone.md).
///
/// Only ever adds: audio that comes is written, whatever its time stamp says.
///
/// `@unchecked Sendable`: one audio queue writes at a time, and the control
/// side (``pad(through:)``) only while none does; the lock makes that safe
/// should they ever meet.
final class LaneRecording: @unchecked Sendable {
    let file: AVAudioFile
    private let anchor: Double
    fileprivate let now: () -> Double
    private let tail: LaneTail?
    private let silence: AVAudioPCMBuffer?

    private let lock = NSLock()
    // Under the lock.
    private var frames: Int64 = 0
    private var filled: Int64 = 0
    private var hasFailed = false
    private var firstAudio: Double?
    private var holes = 0
    /// The hole that is open now is counted already.
    private var isInHole = false
    private var badStamps = 0
    /// When the audio written last ended; nil = none yet.
    private var end: Double?

    /// Later than this after the last audio is a hole. Less is the unrest of
    /// time stamps, and filling it would be heard as a click.
    static let hole = 0.05

    fileprivate static let log = Logger(subsystem: "dev.kleoth", category: "MeetingLanes")

    /// Puts silence into `file` (tests make it fail).
    var writeSilence: (AVAudioPCMBuffer) throws -> Void

    /// - Parameters:
    ///   - anchor: host seconds of frame 0.
    ///   - now: host seconds, now.
    init(file: AVAudioFile, anchor: Double, tail: LaneTail? = nil, now: @escaping () -> Double = LaneRecording.hostSeconds) {
        self.file = file
        self.anchor = anchor
        self.tail = tail
        self.now = now
        writeSilence = { try file.write(from: $0) }
        silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384)
        if let silence {
            silence.frameLength = silence.frameCapacity
            for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
    }

    static func hostSeconds() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    /// Writes `seconds` of audio that began at host second `moment`. `write`
    /// puts it into `file` and returns the frames that took. `arrival` = the
    /// host second it came, when that isn't now (``LaneWriter``).
    func append(at moment: Double, seconds: Double, arrival: Double? = nil, _ write: () throws -> AVAudioFrameCount) {
        lock.lock()
        defer { lock.unlock() }
        let moment = plausible(moment, seconds: seconds, arrival: arrival ?? now())
        var isLinedUp = true
        if end.map({ moment - $0 > Self.hole }) ?? true {
            openHole()
            isLinedUp = fill(to: moment)
            tail?.moveUp(to: moment)
        } else {
            tail?.moveUp(to: moment, ifBehind: 1)   // a block it could not convert
        }
        if firstAudio == nil { firstAudio = moment }
        do {
            frames += Int64(try write())
            // Not after a write that failed, of audio or of the silence before
            // it: the next buffer then finds a hole.
            if isLinedUp {
                end = moment + seconds
                isInHole = false
            }
        } catch {
            hasFailed = true
        }
    }

    /// Silence up to host second `moment`, while no device brings audio. A lane
    /// that never had any stays empty: that is how a lost one is recognized.
    func pad(through moment: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let end, moment > end, moment <= now() else { return }
        openHole()
        tail?.moveUp(to: moment)
        if fill(to: moment) { self.end = moment }
    }

    private func openHole() {
        if end != nil, !isInHole { holes += 1 }
        isInHole = true
    }

    /// A time that can't be this audio's (a driver without a host clock) is
    /// read as "it just arrived", so it can't write hours of silence.
    private func plausible(_ moment: Double, seconds: Double, arrival: Double) -> Double {
        if moment >= anchor - 1 && moment + seconds <= arrival + 1 { return moment }
        badStamps += 1
        return arrival - seconds
    }

    /// False when some of the silence could not be written.
    private func fill(to moment: Double) -> Bool {
        let rate = file.processingFormat.sampleRate
        var missing = Int64(((moment - anchor) * rate).rounded()) - frames
        guard missing > 0 else { return true }
        guard let silence else { return false }
        while missing > 0 {
            silence.frameLength = AVAudioFrameCount(min(missing, Int64(silence.frameCapacity)))
            do {
                try writeSilence(silence)
            } catch {
                hasFailed = true
                return false
            }
            frames += Int64(silence.frameLength)
            filled += Int64(silence.frameLength)
            missing -= Int64(silence.frameLength)
        }
        return true
    }

    /// Frames in the file, silence included.
    var framesWritten: Int64 { lock.withLock { frames } }
    /// Those of them that are silence written here.
    var framesFilled: Int64 { lock.withLock { filled } }
    /// A write failed.
    var didFail: Bool { lock.withLock { hasFailed } }

    /// What the log says of the lane: times and counts only. "Behind" is how
    /// much earlier its last audio sits in the file than it was heard.
    var summary: String {
        lock.withLock {
            guard let firstAudio, let end else { return "no audio, \(badStamps) bad stamps, failed \(hasFailed)" }
            let rate = file.processingFormat.sampleRate
            func seconds(_ value: Double) -> String { String(format: "%.3f s", value) }
            return "first audio " + String(format: "%+.3f s", firstAudio - anchor)
                + ", \(holes) hole\(holes == 1 ? "" : "s"), " + seconds(Double(filled) / rate) + " silence, behind "
                + seconds(end - anchor - Double(frames) / rate) + ", \(badStamps) bad stamps, failed \(hasFailed)"
        }
    }

    /// After the last write. The encoder's last packets reach the file before
    /// the lane is finished (`close()` is macOS 15+; on 14, the release).
    /// `name` is for the log.
    func close(as name: String) {
        if #available(macOS 15.0, *) { file.close() }
        // A notice, so it is still there days after the meeting.
        Self.log.notice("\(name, privacy: .public) lane: \(self.summary, privacy: .public)")
    }
}

/// Writes a lane on a queue of its own, for audio whose thread must not wait:
/// a long hole takes seconds to fill (1.6 s for 10 minutes of the other side),
/// and Core Audio drops what comes while its callback runs. Every buffer is
/// copied and written in the order it came.
final class LaneWriter: @unchecked Sendable {
    let lane: LaneRecording
    private let feeder: LaneTailFeeder?
    private let queue: DispatchQueue
    /// Seconds of sound that may wait: on a disk that stands still, memory
    /// must not grow for as long as the meeting lasts.
    private let limit: Double
    private let waiting = OSAllocatedUnfairLock(initialState: (seconds: 0.0, dropped: 0))

    /// Only the queue reads it, after its maker is done with it.
    private struct Copy: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }

    init(
        lane: LaneRecording, feeder: LaneTailFeeder?,
        queue: DispatchQueue = DispatchQueue(label: "dev.kleoth.lane", qos: .userInitiated), limit: Double = 60
    ) {
        self.lane = lane
        self.feeder = feeder
        self.queue = queue
        self.limit = limit
    }

    /// Frames that found too much waiting. Each stretch of them is a hole.
    var framesDropped: Int { waiting.withLock { $0.dropped } }

    /// `buffer` is the caller's again when this returns.
    func take(_ buffer: AVAudioPCMBuffer, at moment: Double) {
        let arrival = lane.now()
        let frames = Int(buffer.frameLength), seconds = Double(frames) / buffer.format.sampleRate
        let limit = limit
        let hasRoom = waiting.withLock { waiting in
            guard waiting.seconds + seconds <= limit else {
                waiting.dropped += frames
                return false
            }
            waiting.seconds += seconds
            return true
        }
        // Left out, it is a hole, filled at the next one written.
        guard hasRoom else { return }
        let copy = Self.copy(buffer)
        queue.async { [self] in
            defer { waiting.withLock { $0.seconds -= seconds } }
            guard let buffer = copy?.buffer else { return }
            lane.append(at: moment, seconds: seconds, arrival: arrival) {
                try lane.file.write(from: buffer)
                return buffer.frameLength
            }
            feeder?.feed(buffer)
        }
    }

    /// After the last ``take(_:at:)``: writes what waits, then closes the file.
    func close(as name: String) {
        queue.sync { lane.close(as: name) }
        let dropped = framesDropped
        if dropped > 0 { LaneRecording.log.error("\(name, privacy: .public) lane: \(dropped, privacy: .public) frames left out, the disk was too slow") }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> Copy? {
        guard buffer.frameLength > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let bytes = source.mData, let room = target.mData else { return nil }
            memcpy(room, bytes, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return Copy(buffer: copy)
    }
}
