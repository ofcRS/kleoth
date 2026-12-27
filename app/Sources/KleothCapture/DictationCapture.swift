import Foundation
import AVFoundation
import Accelerate
import KleothCore
import os

/// Failures a dictation capture can report to the controller.
public enum DictationCaptureError: Error, Sendable, LocalizedError {
    /// There is no input device, or it has no usable format (no channels or a
    /// zero sample rate).
    case noInputDevice
    /// Microphone access has been denied for this app in System Settings.
    case microphoneDenied
    /// The microphone would not open or start.
    case engineFailed(any Error)
    /// The destination file could not be created, or every buffer write failed
    /// and nothing at all was captured.
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .noInputDevice:
            return "No microphone input is available."
        case .microphoneDenied:
            return "Kleoth needs microphone access to dictate."
        case .engineFailed(let error):
            return "Couldn't start the microphone (\(error.localizedDescription))."
        case .writeFailed:
            return "Couldn't write the dictation audio."
        }
    }
}

/// A finished dictation clip on disk.
public struct DictationCaptureResult: Sendable {
    public let fileURL: URL
    public let durationSeconds: Double
    public let sampleRate: Double
    /// `true` when a device switch stopped the capture early
    /// and no other microphone took over: the clip is whatever was written
    /// before the switch, so the caller must say it is partial rather than let
    /// a truncated sentence look complete.
    public let interrupted: Bool

    public init(fileURL: URL, durationSeconds: Double, sampleRate: Double, interrupted: Bool = false) {
        self.fileURL = fileURL
        self.durationSeconds = durationSeconds
        self.sampleRate = sampleRate
        self.interrupted = interrupted
    }
}

/// Captures one dictation utterance through an ``InputUnit`` of its **own**,
/// writing speech-rate (64 kbps) AAC to a temp file.
///
/// Its own unit, because a dictation must be able to start while a meeting
/// recording is already running on the same device (accepted v1 consequence:
/// words dictated during a meeting also land in that meeting's `mic.m4a`).
///
/// Not an `AVAudioEngine` since 2026-12-27: with a Bluetooth headset another
/// app holds in call mode, an engine's start waited 3 s every time and a
/// push-to-talk press was over before the microphone opened (see ``InputUnit``).
///
/// Buffers are written on the unit's queue into a preopened `AVAudioFile`; two
/// heap words (``RenderLevel`` for the meter, ``RenderCounter`` for the frame
/// total) and a ``RenderFlag`` for write failure go with them. The rich outcome
/// is assembled in ``stop(minimumSeconds:)``, after `InputUnit.stop()` has
/// delivered the last buffer.
///
/// The type is deliberately **not** `Sendable`: it is created by, and read only
/// from, the `@MainActor` dictation controller. The pieces the unit's queue
/// touches are the `@unchecked Sendable` heap words above.
///
/// The unit is **per session, not per instance**: whatever keeps an input
/// device open pins a Bluetooth headset in the hands-free profile (16 kHz mic,
/// phone-quality playback). Probed 2026-09-07 with a WH-1000XM5 and an engine:
/// the output stayed at 16 kHz for as long as a stopped engine existed.
@available(macOS 14.4, *)
public final class DictationCapture {
    /// The microphone of the session in flight. Opened in `start()`, released
    /// by `quiesce()` on every exit — see the type comment for why it must go
    /// with the session.
    private var input: InputUnit?

    /// The session is on the system input and follows it when it changes: no
    /// pick, or a picked microphone that isn't there (any more).
    private var followsDefault = true

    /// Destination for the session in flight. Released in `stop`/`cancel`,
    /// which flushes and closes the AAC file.
    private var file: AVAudioFile?

    /// URL of the session in flight, `nil` when idle.
    private var currentURL: URL?

    /// Native sample rate of the tap, captured at `start` so the duration can
    /// be derived from the frame count.
    private var captureSampleRate: Double = AudioFormat.defaultSampleRate

    /// `true` between a successful `start()` and `stop`/`cancel`.
    private var running = false

    /// Raised when a device switch quiesced this session early; read out into
    /// ``DictationCaptureResult/interrupted`` by `stop`. Main-thread only (device
    /// changes hop there).
    private var interrupted = false

    /// Raised (write-only) by the unit's queue when a buffer write fails.
    private let writeFailed = RenderFlag()
    /// Latest buffer RMS, for the pill's level meter.
    private let level = RenderLevel()
    /// Total frames handed to the writer, for the clip duration.
    private let frames = RenderCounter()

    /// When `start()` was called, for the log line at `stop`.
    private var startedAt = ContinuousClock.now

    private static let log = Logger(subsystem: "dev.kleoth", category: "Dictation")

    public init() {}

    /// `true` while a capture session is in flight.
    public var isRunning: Bool { running }

    /// The microphone to open — a CoreAudio device UID from Settings or the
    /// pill's menu — or nil for the system input. Read once per `start()`;
    /// a change takes effect on the next session. A pick that is not
    /// connected falls back to the system input (`InputDevices.captureDevice`).
    public var inputDeviceId: String?

    /// Raw RMS of the latest captured buffer, clamped to `0…1`.
    ///
    /// A single-word heap read; read it from the owning (main) actor only —
    /// Swift 6 permits no other caller for a non-`Sendable` class anyway.
    public var currentLevel: Float {
        min(max(level.value, 0), 1)
    }

    /// Seconds captured so far. The same benign race as ``currentLevel``.
    public var capturedSeconds: Double {
        captureSampleRate > 0 ? Double(frames.value) / captureSampleRate : 0
    }

    /// Starts capturing into a fresh temp file and returns its URL.
    ///
    /// Every precondition is checked **before** any state is mutated, and the
    /// failure path of the start deletes the file it just created, so a throw always leaves the instance idle with no temp file
    /// behind. Calling `start()` while already running returns the in-flight
    /// URL unchanged.
    @discardableResult
    public func start() throws -> URL {
        if running, let currentURL { return currentURL }

        // 1. Permission. `.denied` is the only status that can never produce
        //    audio; `.notDetermined` triggers the system prompt on start.
        guard AVCaptureDevice.authorizationStatus(for: .audio) != .denied else {
            throw DictationCaptureError.microphoneDenied
        }

        // 2. The microphone, opened but not running. A local until the session
        //    is live, so every throw below frees it (see the type comment).
        startedAt = .now
        quiesce()   // never two sessions
        guard let device = InputDevices.captureDevice(for: inputDeviceId) else {
            throw DictationCaptureError.noInputDevice
        }
        let (unit, followsDefault) = try Self.open(device.id, isPick: device.isPick)

        // 3. Destination. Opened up front so the render thread never touches
        //    the file-creation path.
        let directory = Self.tempDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw DictationCaptureError.writeFailed
        }
        let url = directory.appendingPathComponent("dictation-\(UUID().uuidString).m4a")
        let audioFile: AVAudioFile
        do {
            audioFile = try AudioFormat.openAACFile(
                at: url,
                sampleRate: unit.format.sampleRate,
                channels: Int(unit.format.channelCount),
                bitRate: DictationDefaults.captureBitRate
            )
        } catch {
            Self.discard(url)
            throw DictationCaptureError.writeFailed
        }

        writeFailed.reset()
        level.reset()
        frames.reset()
        interrupted = false

        do {
            try start(unit, writingTo: audioFile)
        } catch {
            // Roll all the way back: no file, no unit (it is freed with this
            // scope), instance still reusable.
            Self.discard(url)
            throw error
        }

        input = unit
        self.followsDefault = followsDefault
        file = audioFile
        currentURL = url
        // Frames are counted at the FILE's rate (see `TapWriter.write`), so the
        // duration stays right even if the device — and its rate — changes.
        captureSampleRate = audioFile.processingFormat.sampleRate
        running = true
        let milliseconds = Int(startedAt.duration(to: .now) / .milliseconds(1))
        Self.log.info("microphone open in \(milliseconds, privacy: .public) ms, \(unit.format.sampleRate, privacy: .public) Hz, \(unit.format.channelCount, privacy: .public) ch")
        return url
    }

    private static let blockFrames: AVAudioFrameCount = 2048

    /// The picked microphone, or the system input when the pick would not open.
    private static func open(_ device: AudioObjectID, isPick: Bool) throws -> (unit: InputUnit, followsDefault: Bool) {
        do {
            return (try InputUnit(device: device), !isPick)
        } catch {
            if isPick, let fallback = InputDevices.defaultInputId(), fallback != device {
                log.error("the picked microphone did not open (\(error.localizedDescription, privacy: .public)): using the system input")
                if let unit = try? InputUnit(device: fallback) { return (unit, true) }
            }
            throw error as? DictationCaptureError ?? .engineFailed(error)
        }
    }

    /// Starts `unit` into `file`: one converted file write plus two heap-word
    /// stores a block, on the unit's queue.
    private func start(_ unit: InputUnit, writingTo file: AVAudioFile) throws {
        guard let writer = TapWriter(file: file, sourceFormat: unit.format, bufferSize: Self.blockFrames) else {
            throw DictationCaptureError.writeFailed
        }
        let failed = writeFailed
        let meter = level
        let counter = frames
        let box = OwnerBox(self)
        do {
            try unit.start(blockFrames: Self.blockFrames, onBuffer: { buffer in
                let written: AVAudioFrameCount
                do {
                    written = try writer.write(buffer)
                } catch {
                    failed.raise()
                    return
                }
                counter.add(UInt64(written))
                let frameLength = buffer.frameLength
                if frameLength > 0, let data = buffer.floatChannelData {
                    // `vDSP_measqv` returns the MEAN of squares, so `sqrt` of it IS
                    // the RMS — no divide-by-N is missing (see CLAUDE.md).
                    var meanSquare: Float = 0
                    vDSP_measqv(data[0], 1, &meanSquare, vDSP_Length(frameLength))
                    meter.store(meanSquare > 0 ? sqrt(meanSquare) : 0)
                }
            }, onChange: {
                DispatchQueue.main.async { box.owner?.handleDeviceChange() }
            })
        } catch {
            throw DictationCaptureError.engineFailed(error)
        }
    }

    /// Stops the microphone, finalizes the file, and describes the clip.
    ///
    /// Returns `nil` — deleting the file — when nothing was captured or the
    /// clip is shorter than `minimumSeconds` (a chord tapped by accident must
    /// never reach the network). Throws ``DictationCaptureError/writeFailed``
    /// only when the writer reported a failure *and* no frames at all
    /// made it to disk; a partial write keeps whatever was captured.
    public func stop(minimumSeconds: Double) throws -> DictationCaptureResult? {
        guard running else { return nil }
        let url = currentURL
        let stoppedAt = ContinuousClock.now

        let dropped = quiesce()
        // Releasing the last reference flushes and closes the AAC file. The
        // flag/counter are read only after this point.
        file = nil
        running = false
        currentURL = nil

        let frameCount = frames.value
        let didFail = writeFailed.isRaised
        let wasInterrupted = interrupted
        let rate = captureSampleRate
        level.reset()
        interrupted = false

        guard let url else { return nil }
        if didFail, frameCount == 0 {
            Self.discard(url)
            throw DictationCaptureError.writeFailed
        }

        let duration = rate > 0 ? Double(frameCount) / rate : 0
        let held = Double(startedAt.duration(to: stoppedAt) / .milliseconds(1)) / 1000
        Self.log.info("captured \(duration, format: .fixed(precision: 2), privacy: .public) s in \(held, format: .fixed(precision: 2), privacy: .public) s, \(dropped, privacy: .public) frames dropped")
        guard frameCount > 0, duration >= minimumSeconds else {
            Self.discard(url)
            return nil
        }
        return DictationCaptureResult(
            fileURL: url,
            durationSeconds: duration,
            sampleRate: rate,
            interrupted: wasInterrupted
        )
    }

    /// Stops the microphone and deletes the clip. Idempotent.
    public func cancel() {
        let url = currentURL
        quiesce()
        file = nil
        running = false
        currentURL = nil
        level.reset()
        interrupted = false
        if let url { Self.discard(url) }
    }

    // MARK: - Preparation for upload

    /// Produces the mono, loudness- and peak-normalized file that is uploaded
    /// to Scribe, encoded at ``DictationDefaults/captureBitRate``.
    ///
    /// This reuses the tested meeting mixer with a deliberately missing second
    /// channel: `ChannelAudio.mixToMono` decodes a non-existent file to `nil`,
    /// so a single-source mix is exactly "downmix to mono at the source rate,
    /// normalize loudness, peak-normalize" with no new DSP. CPU-bound — call it
    /// from `Task.detached`, never on the main actor.
    ///
    /// - Parameter outputURL: where to write; defaults to a fresh
    ///   ``preparedURL(for:)``. Pass one when the caller must be able to delete
    ///   the file without waiting for this call to return (see
    ///   `DictationController.shutdown()`).
    /// - Returns: a sibling `prep-<uuid>.m4a` next to `raw`.
    /// - Throws: `ChannelAudio.AudioError` or an `AVAudioFile` error; the
    ///   controller surfaces it on the pill.
    public static func prepareForUpload(_ raw: URL, outputURL: URL? = nil) throws -> URL {
        let output = outputURL ?? preparedURL(for: raw)
        return try ChannelAudio.mixToMono(
            channel0: raw,
            channel1: URL(fileURLWithPath: "/nonexistent-dictation-channel"),
            outputURL: output,
            bitRate: DictationDefaults.captureBitRate
        )
    }

    /// The destination `prepareForUpload` writes to: a fresh `prep-<uuid>.m4a`
    /// beside `raw`. Exposed so a caller can register the path for cleanup
    /// *before* the (detached, CPU-bound) preparation starts.
    public static func preparedURL(for raw: URL) -> URL {
        raw
            .deletingLastPathComponent()
            .appendingPathComponent("prep-\(UUID().uuidString).m4a")
    }

    /// Deletes a temp clip, ignoring "already gone". Safe to call twice.
    public static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// `$TMPDIR/kleoth-dictation/` — every raw and prepared clip lives here
    /// while its run is in flight. A run that ends without a transcript moves
    /// its clip to `<output>/dictations/audio/` (`DictationAudioStore`); every
    /// other clip is deleted when the run exits.
    public static func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-dictation", isDirectory: true)
    }

    /// Deletes clips left behind by a crash. Run once at launch.
    ///
    /// Only files whose modification date is older than `seconds` are removed,
    /// so a capture in flight in another (or this) process is never touched.
    public static func sweepStaleClips(olderThan seconds: TimeInterval = 3600) {
        let manager = FileManager.default
        let directory = tempDirectory()
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-seconds)
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let modified = values?.contentModificationDate else { continue }
            if modified < cutoff {
                try? manager.removeItem(at: entry)
            }
        }
    }

    // MARK: - The microphone's life

    /// Stops the microphone and **releases it** — the release is what hands a
    /// Bluetooth headset back to its music profile (see the type comment).
    /// Idempotent. Returns the frames the writer was too slow for.
    @discardableResult
    private func quiesce() -> Int {
        guard let input else { return 0 }
        let dropped = input.droppedFrames
        input.stop()
        self.input = nil
        return dropped
    }

    /// The microphone, its format or the system input may have changed under a
    /// live session: a Bluetooth headset switching profiles just after its mic
    /// is opened, AirPods connecting, a dock unplugged. Opens the right
    /// microphone at its new format, converting into the already-open file
    /// (`TapWriter`) so the clip continues. Only when no microphone is left, or
    /// it won't open, does the session quiesce with `interrupted` set, keeping
    /// whatever was captured.
    ///
    /// - Parameter isLastTry: macOS may name the new system input a moment
    ///   after the old one is gone, so giving up waits for one more look.
    private func handleDeviceChange(isLastTry: Bool = false) {
        guard running, let input, let file else { return }
        switch input.change(followsDefault: followsDefault) {
        case .keep:
            return
        case .giveUp:
            level.reset()
            if isLastTry { return giveUp() }
            let box = OwnerBox(self)
            let device = input.device
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let owner = box.owner, owner.input?.device == device else { return }
                owner.handleDeviceChange(isLastTry: true)
            }
        case .reopen(let device):
            // The old unit's last buffers first (one file, one writer at a
            // time); it lets go only once the new one runs, or a headset would
            // leave call mode in between and change its format again.
            input.mute()
            if device != input.device { followsDefault = true }
            do {
                let unit = try InputUnit(device: device)
                try start(unit, writingTo: file)
                self.input = unit
                input.stop()
                Self.log.info("the microphone changed: open again at \(unit.format.sampleRate, privacy: .public) Hz, \(unit.format.channelCount, privacy: .public) ch")
            } catch {
                Self.log.error("the microphone changed and did not open again: \(error.localizedDescription, privacy: .public)")
                giveUp()
            }
        }
    }

    /// The session keeps what it captured but the microphone is released now:
    /// a dead one would still pin the headset's profile until `stop()`. The
    /// meter is zeroed because the owner polls `currentLevel` at 20 Hz and a
    /// frozen last reading keeps the pill looking live.
    private func giveUp() {
        quiesce()
        interrupted = true
        level.reset()
    }

    /// Carries a weak reference to the owning capture across the `@Sendable`
    /// device-change handler.
    ///
    /// `@unchecked Sendable` is sound because the box does nothing but hand the
    /// reference back on the main queue — the very thread the
    /// `@MainActor` controller that owns this `DictationCapture` runs on — so
    /// the capture is still only ever touched from one thread.
    private final class OwnerBox: @unchecked Sendable {
        weak var owner: DictationCapture?
        init(_ owner: DictationCapture) { self.owner = owner }
    }
}
