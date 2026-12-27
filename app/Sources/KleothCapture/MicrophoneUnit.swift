import AVFoundation
import CoreAudio
import Foundation

/// One open microphone as `DictationCapture` uses it: ``InputUnit``, or a fake
/// in tests. Used from one thread.
protocol MicrophoneUnit: AnyObject {
    var device: AudioObjectID { get }
    /// What `start` delivers.
    var format: AVAudioFormat { get }
    /// Seconds from a sound to the host time its sample carries.
    var latency: Double { get }

    /// Starts the microphone. `onBuffer` gets blocks of `blockFrames` on the
    /// unit's own queue, the rest at `mute`/`stop`; a block is valid only inside
    /// the call. `held`: nothing is delivered before `release`, and `onEvent`
    /// says when the first audio is there; `waitsForSound`: the first that isn't
    /// all zeros, which are left out. `onEvent` comes on any thread.
    func start(
        held: Bool, waitsForSound: Bool, blockFrames: AVAudioFrameCount,
        onBuffer: @escaping InputRelay.Handler, onEvent: @escaping @Sendable (MicrophoneEvent) -> Void
    ) throws
    /// Delivers what a held unit has from host time `time` on (nil = all), and
    /// everything after it.
    func release(after time: Double?)
    /// Delivers what was captured and nothing after it, with the device still running.
    func mute()
    /// Stops and frees the microphone and delivers what was captured. No buffer
    /// arrives after it returns. Idempotent.
    func stop()

    /// Host seconds of the first buffer, zeros left out or not.
    var bufferStart: Double? { get }
    /// Host seconds of the first frame taken and of the end of the last one.
    var audioStart: Double? { get }
    var audioEnd: Double? { get }
    /// The same of the first buffer that wasn't all zeros.
    var firstSound: Double? { get }
    /// Buffers come, if only zeros.
    var isDelivering: Bool { get }
    /// Frames lost because the writer stood still for seconds.
    var droppedFrames: Int { get }
    var failedRenders: Int { get }

    /// What to do after `.changed`.
    func change(followsDefault: Bool) -> MicrophoneChange
    /// What it brings can still be written as it comes.
    var stillCaptures: Bool { get }
}

enum MicrophoneEvent: Sendable {
    /// A held unit has its first audio.
    case firstAudio
    /// The device, its format, the unit or the system input may have changed.
    case changed
    /// Core Audio restarted: every device has a new id.
    case serviceRestarted
}

enum MicrophoneChange: Equatable {
    case keep
    case reopen(AudioObjectID)
    case giveUp

    /// A capture on the system input follows it; one on a picked microphone
    /// stays there until the microphone goes away.
    static func decide(
        open: AudioObjectID, isAlive: Bool, isUnchanged: Bool, followsDefault: Bool, defaultInput: AudioObjectID?
    ) -> MicrophoneChange {
        let target = followsDefault || !isAlive ? defaultInput : open
        guard let target, target != open else {
            guard isAlive else { return .giveUp }
            return isUnchanged ? .keep : .reopen(open)
        }
        return .reopen(target)
    }
}

/// Where a capture gets its microphones and its time; tests bring their own.
struct Microphones {
    var isDenied: () -> Bool = { AVCaptureDevice.authorizationStatus(for: .audio) == .denied }
    var find: (String?) -> (id: AudioObjectID, isPick: Bool)? = { InputDevices.captureDevice(for: $0) }
    var systemInput: () -> AudioObjectID? = { InputDevices.defaultInputId() }
    var open: (AudioObjectID) throws -> any MicrophoneUnit = { try InputUnit(device: $0) }
    /// Host time in seconds, as the units stamp their audio.
    var now: () -> Double = { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    /// Until the next try after a microphone didn't open or none is there.
    var retryDelay = 0.5
    /// A recording's tries come further and further apart, up to this.
    var longestRetryDelay = 5.0
    /// How long a capture looks for a microphone that works, the wait for a new
    /// one's first sound included.
    var patience = 3.0
    /// What a microphone gets for its first buffer, however long it took to open.
    var firstBufferWait = 1.0
}

/// What a finished clip is worth, from how long the user spoke and what was captured.
enum ClipVerdict: Equatable {
    /// A tap by accident: dropped without a word.
    case tooShort
    /// The user spoke, and there is next to nothing: said, not dropped quietly.
    case missed
    /// A noticeable part is missing.
    case partial
    case whole

    /// From here on a hold is speech, not a tap.
    static let spokenHold = 1.0
    /// About one short word. A change of microphone costs less when all goes well.
    static let noticeableGap = 0.3
    /// Two clocks (the microphone's and the Mac's) drift apart over a long clip.
    static let driftAllowance = 0.001
    /// Speech usually starts a moment after the press; a second is too late for it.
    static let lateStart = 1.0

    /// - Parameters:
    ///   - held: seconds from the press to the stop.
    ///   - lead: seconds from the press to the first audio; nil = none came.
    ///   - wakingGap: seconds lost to a change of microphone before any sound: a
    ///     headset that is still waking has none to lose, for a second at most.
    ///   - wakingZeros: seconds of zeros left out before any sound, however long.
    ///   - captured: seconds in the file.
    static func judge(held: Double, lead: Double?, wakingGap: Double = 0, wakingZeros: Double = 0, captured: Double, minimum: Double) -> ClipVerdict {
        guard captured > 0, captured >= minimum else { return held > spokenHold ? .missed : .tooShort }
        let lead = max(0, lead ?? 0)
        if lead > lateStart { return .partial }
        return held - lead - min(wakingGap, lateStart) - wakingZeros - captured > noticeableGap + held * driftAllowance ? .partial : .whole
    }
}
