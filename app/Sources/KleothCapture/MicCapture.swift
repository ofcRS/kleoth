import AVFoundation
import Foundation

/// The microphone lane of a meeting: a ``MicrophoneFeed`` written to one file
/// that ``LaneRecording`` keeps on the session's time line.
///
/// The file is opened once, at the first microphone's format; one that comes
/// later is converted into it (``TapWriter``), and the time without any is
/// silence. The microphone goes with `stop()`: a device still open would hold a
/// Bluetooth headset in its phone quality through the whole combine.
public final class MicCapture {
    /// One session: what the audio queue writes to, and the microphone.
    private struct Session {
        let feed: MicrophoneFeed
        let lane: LaneRecording
    }

    /// The lane, made with the first microphone's format. On the feed's queue.
    private final class LaneBox: @unchecked Sendable {
        var lane: LaneRecording?
    }

    private var session: Session?
    private let microphones: Microphones

    /// Meter for the pill: the loudest channel's RMS in the latest block. Stored
    /// on the microphone's queue, read from the main actor without a hop — see
    /// ``LevelWord`` for the (deliberate, benign) race that buys. Reset on
    /// start, on stop and while no microphone works.
    let level = LevelWord()

    public convenience init() { self.init(microphones: .forRecording) }

    init(microphones: Microphones) { self.microphones = microphones }

    deinit { stop() }

    /// The microphone to open — a CoreAudio device UID — or nil for the
    /// system input. Read once per `start(writingTo:)`; a pick that is not
    /// connected falls back to the system input (`InputDevices.captureDevice`).
    public var inputDeviceId: String?

    /// "Check that": the lane that also gets every block, at 16 kHz mono
    /// (live-check design §3.2). Set by `Recorder` before `start`, cleared
    /// after `stop`; nil = no tail.
    var tail: LaneTail?

    private static let blockFrames: AVAudioFrameCount = 2048

    /// Records the microphone into a new file at `outputURL` until ``stop()``.
    /// Frame 0 of the file is host second `anchor` (nil = now).
    ///
    /// Idempotent: a second call while already running is a no-op. Throws when
    /// there is no microphone or none starts.
    public func start(writingTo outputURL: URL, anchor: Double? = nil) throws {
        guard session == nil else { return }
        framesWritten = 0
        didEncounterWriteFailure = false
        level.reset()

        let box = LaneBox()
        let anchor = anchor ?? microphones.now()
        let (tail, level, now) = (tail, level, microphones.now)
        let feed = MicrophoneFeed(microphones: microphones, blockFrames: Self.blockFrames, makeHandler: { format in
            let lane = try box.lane ?? LaneRecording(
                file: AudioFormat.openAACFile(at: outputURL, sampleRate: format.sampleRate, channels: Int(format.channelCount)),
                anchor: anchor, tail: tail, now: now
            )
            box.lane = lane
            guard let writer = TapWriter(file: lane.file, sourceFormat: format, bufferSize: Self.blockFrames) else {
                throw ChannelAudio.AudioError.formatUnavailable
            }
            let feeder = tail?.makeFeeder(for: format, bufferSize: Self.blockFrames, catchUp: false)
            return { buffer, moment in
                if let channels = buffer.floatChannelData, buffer.frameLength > 0 {
                    level.storeLoudestRMS(of: channels, channelCount: Int(buffer.format.channelCount), stride: buffer.stride, frames: Int(buffer.frameLength))
                }
                lane.append(at: moment, seconds: Double(buffer.frameLength) / buffer.format.sampleRate) { try writer.write(buffer) }
                // After the file: the recording never waits on the tail.
                feeder?.feed(buffer)
            }
        }, report: { report in
            switch report {
            case .quiet: level.reset()   // a dead lane must not freeze the pill's bar
            case .silence(let moment): box.lane?.pad(through: moment)
            case .lost, .back: break
            }
        })
        try feed.start(inputDeviceId)
        guard let lane = box.lane else { return feed.stop() }
        session = Session(feed: feed, lane: lane)
    }

    /// Ends the microphone, writes what is left and closes the file. Idempotent.
    public func stop() {
        guard let session else { return }
        self.session = nil
        session.feed.stop()
        level.reset()   // after the last block, so no late store survives
        session.lane.close(as: "mic")
        framesWritten = session.lane.framesWritten
        didEncounterWriteFailure = session.lane.didFail
    }

    /// `true` if a write failed during the last session. Valid after ``stop()``.
    public private(set) var didEncounterWriteFailure = false

    /// Frames in the last session's file, at its rate, silence included, for
    /// the lane's exact finish (`CaptureLaneFile`). Valid after ``stop()``.
    public private(set) var framesWritten: Int64 = 0
}
