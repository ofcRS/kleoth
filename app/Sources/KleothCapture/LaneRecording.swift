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
    private let now: () -> Double
    private let tail: LaneTail?
    private let silence: AVAudioPCMBuffer?

    private let lock = NSLock()
    // Under the lock.
    private var frames: Int64 = 0
    private var filled: Int64 = 0
    private var hasFailed = false
    /// When the audio written last ended; nil = none yet.
    private var end: Double?

    /// Later than this after the last audio is a hole. Less is the unrest of
    /// time stamps, and filling it would be heard as a click.
    static let hole = 0.05

    /// - Parameters:
    ///   - anchor: host seconds of frame 0.
    ///   - now: host seconds, now.
    init(file: AVAudioFile, anchor: Double, tail: LaneTail? = nil, now: @escaping () -> Double = LaneRecording.hostSeconds) {
        self.file = file
        self.anchor = anchor
        self.tail = tail
        self.now = now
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
    /// puts it into `file` and returns the frames that took.
    func append(at moment: Double, seconds: Double, _ write: () throws -> AVAudioFrameCount) {
        lock.lock()
        defer { lock.unlock() }
        let moment = plausible(moment, seconds: seconds)
        if end.map({ moment - $0 > Self.hole }) ?? true {
            fill(to: moment)
            tail?.moveUp(to: moment)
        }
        do {
            frames += Int64(try write())
            // Only now: after a write that failed, the next buffer finds a hole.
            end = moment + seconds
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
        fill(to: moment)
        tail?.moveUp(to: moment)
        self.end = moment
    }

    /// A time that can't be this audio's (a driver without a host clock) is
    /// read as "it just arrived", so it can't write hours of silence.
    private func plausible(_ moment: Double, seconds: Double) -> Double {
        let now = now()
        return moment >= anchor - 1 && moment + seconds <= now + 1 ? moment : now - seconds
    }

    private func fill(to moment: Double) {
        guard let silence else { return }
        let rate = file.processingFormat.sampleRate
        var missing = Int64(((moment - anchor) * rate).rounded()) - frames
        while missing > 0 {
            silence.frameLength = AVAudioFrameCount(min(missing, Int64(silence.frameCapacity)))
            do {
                try file.write(from: silence)
            } catch {
                hasFailed = true
                return
            }
            frames += Int64(silence.frameLength)
            filled += Int64(silence.frameLength)
            missing -= Int64(silence.frameLength)
        }
    }

    /// Frames in the file, silence included.
    var framesWritten: Int64 { lock.withLock { frames } }
    /// Those of them that are silence written here.
    var framesFilled: Int64 { lock.withLock { filled } }
    /// A write failed.
    var didFail: Bool { lock.withLock { hasFailed } }

    /// After the last write. The encoder's last packets reach the file before
    /// the lane is finished (`close()` is macOS 15+; on 14, the release).
    func close() {
        if #available(macOS 15.0, *) { file.close() }
    }
}
