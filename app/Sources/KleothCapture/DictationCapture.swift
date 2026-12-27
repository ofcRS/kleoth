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
    /// The user held long enough to speak, and next to nothing was captured.
    case nothingRecorded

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
        case .nothingRecorded:
            return "The microphone didn't record. Try again."
        }
    }
}

/// A finished dictation clip on disk.
public struct DictationCaptureResult: Sendable {
    public let fileURL: URL
    public let durationSeconds: Double
    public let sampleRate: Double
    /// `true` when a noticeable part is missing (``ClipVerdict``): a device
    /// change stopped the capture early or cost too much of it, or the first
    /// audio came late. The caller must say so rather than let a truncated
    /// sentence look complete.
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
    private var input: (any MicrophoneUnit)?

    /// The next microphone while one replaces another: it runs, `held`, until
    /// its first audio, and `input` goes on until then.
    private var successor: (unit: any MicrophoneUnit, followsDefault: Bool)?
    /// When `successor` was open.
    private var successorSince = 0.0

    /// `input` was muted: it can't bring usable audio any more.
    private var isInputSpent = false

    /// This search opened a microphone again after its time was up.
    private var hadExtraTry = false

    /// Core Audio restarted and `input` still carries a device id from before.
    private var isInputIdStale = false

    /// When the search for a working microphone began; nil = none is on.
    private var searchingSince: Double?
    /// Only the last timer of a search counts.
    private var searchTurn = 0

    private let microphones: Microphones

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

    /// Raised when no microphone was left for this session; read out into
    /// ``DictationCaptureResult/interrupted`` by `stop`. Main-thread only (device
    /// changes hop there).
    private(set) var interrupted = false

    /// Raised (write-only) by the unit's queue when a buffer write fails.
    private let writeFailed = RenderFlag()
    /// Latest buffer RMS, for the pill's level meter.
    private let level = RenderLevel()
    /// Total frames handed to the writer, for the clip duration.
    private let frames = RenderCounter()

    /// Host seconds: when `start()` was called, and the first audio and the
    /// first sound of a microphone that has been replaced since.
    private var startedAt = 0.0
    private var firstAudioAt: Double?
    private var firstSoundAt: Double?
    /// Seconds between two microphones that had both sent only zeros so far.
    private var wakingGap = 0.0
    /// Seconds of zeros the new one of them sent before it took over: no word was in them.
    private var wakingZeros = 0.0

    private static let log = Logger(subsystem: "dev.kleoth", category: "Dictation")

    public convenience init() { self.init(microphones: Microphones()) }

    init(microphones: Microphones) { self.microphones = microphones }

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

    /// Seconds from `start()` to the first sound that isn't digital silence; nil
    /// = none yet. A Bluetooth headset sends zeros until its link is up.
    public var firstSoundSeconds: Double? {
        (firstSoundAt ?? input?.firstSound).map { $0 - startedAt }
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
        guard !microphones.isDenied() else {
            throw DictationCaptureError.microphoneDenied
        }

        // 2. The microphone, opened but not running. A local until the session
        //    is live, so every throw below frees it (see the type comment).
        quiesce()   // never two sessions
        startedAt = microphones.now()
        firstAudioAt = nil
        firstSoundAt = nil
        wakingGap = 0
        wakingZeros = 0
        guard let device = microphones.find(inputDeviceId) else {
            throw DictationCaptureError.noInputDevice
        }
        let (unit, followsDefault) = try open(device.id, isPick: device.isPick)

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
            try start(unit, held: false, writingTo: audioFile)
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
        let milliseconds = Int((microphones.now() - startedAt) * 1000)
        Self.log.info("microphone open in \(milliseconds, privacy: .public) ms, \(unit.format.sampleRate, privacy: .public) Hz, \(unit.format.channelCount, privacy: .public) ch")
        return url
    }

    private static let blockFrames: AVAudioFrameCount = 2048

    /// The picked microphone, or the system input when the pick would not open.
    private func open(_ device: AudioObjectID, isPick: Bool) throws -> (unit: any MicrophoneUnit, followsDefault: Bool) {
        do {
            return (try microphones.open(device), !isPick)
        } catch {
            if isPick, let fallback = microphones.systemInput(), fallback != device {
                Self.log.error("the picked microphone did not open (\(error.localizedDescription, privacy: .public)): using the system input")
                if let unit = try? microphones.open(fallback) { return (unit, true) }
            }
            throw error as? DictationCaptureError ?? .engineFailed(error)
        }
    }

    /// Starts `unit` into `file`: one converted file write plus two heap-word
    /// stores a block, on the unit's queue.
    private func start(_ unit: any MicrophoneUnit, held: Bool, waitsForSound: Bool = false, writingTo file: AVAudioFile) throws {
        guard let writer = TapWriter(file: file, sourceFormat: unit.format, bufferSize: Self.blockFrames) else {
            throw DictationCaptureError.writeFailed
        }
        let failed = writeFailed
        let meter = level
        let counter = frames
        let box = OwnerBox(self)
        let id = ObjectIdentifier(unit)
        do {
            try unit.start(held: held, waitsForSound: waitsForSound, blockFrames: Self.blockFrames, onBuffer: { buffer, _ in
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
            }, onEvent: { event in
                DispatchQueue.main.async { box.owner?.handle(event, from: id) }
            })
        } catch {
            throw DictationCaptureError.engineFailed(error)
        }
    }

    /// Stops the microphone, finalizes the file, and describes the clip.
    ///
    /// Returns `nil` — deleting the file — for a chord tapped by accident
    /// (shorter than `minimumSeconds`: it must never reach the network). After
    /// a hold long enough to speak the same clip throws
    /// ``DictationCaptureError/nothingRecorded`` (``ClipVerdict``). Throws
    /// ``DictationCaptureError/writeFailed`` only when the writer reported a failure *and* no frames at all
    /// made it to disk; a partial write keeps whatever was captured.
    public func stop(minimumSeconds: Double) throws -> DictationCaptureResult? {
        guard running else { return nil }
        let url = currentURL
        let held = microphones.now() - startedAt

        let trouble = quiesce()
        let lead = firstAudioAt.map { $0 - startedAt }
        // Closed here, its last packets written, not when the last reference
        // goes (`close()` is macOS 15+; on 14, the release). The flag/counter
        // are read only after this point.
        if #available(macOS 15.0, *) { file?.close() }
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
        let verdict = ClipVerdict.judge(held: held, lead: lead, wakingGap: wakingGap, wakingZeros: wakingZeros, captured: duration, minimum: minimumSeconds)
        Self.log.info("captured \(duration, format: .fixed(precision: 2), privacy: .public) s in \(held, format: .fixed(precision: 2), privacy: .public) s, first audio after \(lead ?? -1, format: .fixed(precision: 2), privacy: .public) s, first sound after \(self.firstSoundSeconds ?? -1, format: .fixed(precision: 2), privacy: .public) s, \(trouble.dropped, privacy: .public) frames dropped, \(trouble.failed, privacy: .public) reads failed")
        switch verdict {
        case .tooShort:
            Self.discard(url)
            return nil
        case .missed:
            Self.discard(url)
            throw DictationCaptureError.nothingRecorded
        case .partial, .whole:
            break
        }
        return DictationCaptureResult(
            fileURL: url,
            durationSeconds: duration,
            sampleRate: rate,
            interrupted: wasInterrupted || verdict == .partial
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
    /// Idempotent. Returns what the microphone could not deliver.
    @discardableResult
    private func quiesce() -> (dropped: Int, failed: Int) {
        // Its audio is all there is since the old one ended.
        if isInputSpent, let successor, successor.unit.audioStart != nil { handOver(to: successor) }
        endSearch()
        guard let input else { return (0, 0) }
        if firstAudioAt == nil { firstAudioAt = input.audioStart }
        if firstSoundAt == nil { firstSoundAt = input.firstSound }
        let trouble = (input.droppedFrames, input.failedRenders)
        input.stop()
        self.input = nil
        isInputSpent = false
        isInputIdStale = false
        return trouble
    }

    /// Something changed under a live session: a Bluetooth headset switching
    /// profiles just after its mic is opened, AirPods connecting, a dock
    /// unplugged. The right microphone is opened at its new format, converting
    /// into the already-open file (`TapWriter`), and the clip continues.
    ///
    /// The old microphone goes on until the new one has its first sound, so
    /// one that won't open costs nothing while the old one works, and a headset
    /// never leaves call mode in between. Only when none works for
    /// `Microphones.patience` seconds does the session end with `interrupted`,
    /// keeping whatever was captured.
    private func handle(_ event: MicrophoneEvent, from id: ObjectIdentifier) {
        guard running, input != nil else { return }
        switch event {
        case .firstAudio:
            guard let successor, ObjectIdentifier(successor.unit) == id, successor.unit.audioStart != nil else { return }
            handOver(to: successor)
        case .changed:
            findMicrophone()
        case .serviceRestarted:
            spendInput()
            dropSuccessor()
            isInputIdStale = true
            openPickAgain()
        }
    }

    /// By its UID: after a restart of Core Audio the ids are new.
    private func openPickAgain() {
        if let device = microphones.find(inputDeviceId) {
            openSuccessor(device.id, followsDefault: !device.isPick)
        } else {
            lookAgain(in: microphones.retryDelay)
        }
    }

    private func findMicrophone() {
        guard running, let input else { return }
        if !isInputSpent, input.change(followsDefault: followsDefault) == .keep { return endSearch() }
        if !input.stillCaptures { spendInput() }   // it may have died while the new one wakes
        if isInputIdStale, successor == nil { return openPickAgain() }
        let current = successor?.unit ?? input
        let follows = successor?.followsDefault ?? followsDefault
        switch current.change(followsDefault: follows) {
        case .keep:
            if successor != nil { return }   // its first audio, or the timer, comes
            openSuccessor(input.device, followsDefault: follows)   // spent, and its device is back as it was
        case .reopen(let device):
            openSuccessor(device, followsDefault: follows || device != current.device)
        case .giveUp:
            dropSuccessor()
            if !input.stillCaptures { spendInput() }
            lookAgain(in: microphones.retryDelay)
        }
    }

    private func openSuccessor(_ device: AudioObjectID, followsDefault: Bool) {
        guard let input, let file else { return }
        if !input.stillCaptures { spendInput() }
        // Past the end of the search, one just opened that changes before its
        // first buffer is opened once more, never twice.
        let isLate = searchingSince.map { microphones.now() - $0 > microphones.patience } ?? false
        guard mayGoOnSearching(sparesNew: !hadExtraTry) else { return }   // may still take the successor there is
        if isLate { hadExtraTry = true }
        dropSuccessor()
        do {
            let unit = try microphones.open(device)
            // An old microphone that works goes on until the new one has sound,
            // if it has sent only zeros so far too. Without one, and with no
            // sound yet, the zeros of a headset that is still waking are kept,
            // as after any cold start.
            let hasSound = firstSoundAt != nil || input.firstSound != nil
            try start(unit, held: true, waitsForSound: hasSound || !isInputSpent, writingTo: file)
            successor = (unit, followsDefault)
            successorSince = microphones.now()
            lookAgain(in: microphones.patience)
        } catch {
            Self.log.error("the microphone changed and did not open: \(error.localizedDescription, privacy: .public)")
            lookAgain(in: microphones.retryDelay)
        }
    }

    /// One file, one writer at a time: the old microphone's last buffers, then
    /// the new one's from that moment on (in the time of the sound, so no word
    /// is written twice).
    private func handOver(to next: (unit: any MicrophoneUnit, followsDefault: Bool)) {
        guard let input else { return }
        input.mute()
        next.unit.release(after: input.audioEnd.map { $0 - input.latency + next.unit.latency })
        if firstAudioAt == nil { firstAudioAt = input.audioStart ?? next.unit.audioStart }
        if firstSoundAt == nil { firstSoundAt = input.firstSound }
        if firstSoundAt == nil, let end = input.audioEnd, let came = next.unit.bufferStart {
            wakingGap += max(0, came - end)
            wakingZeros += max(0, (next.unit.audioStart ?? microphones.now()) - max(end, came))
        }
        successor = nil
        self.input = next.unit
        followsDefault = next.followsDefault
        isInputSpent = false
        isInputIdStale = false
        endSearch()
        input.stop()
        Self.log.info("the microphone changed: open again at \(next.unit.format.sampleRate, privacy: .public) Hz, \(next.unit.format.channelCount, privacy: .public) ch")
    }

    /// `input` brings nothing usable from here on; it stays open, so a headset
    /// stays in call mode. The meter is zeroed: a frozen last reading keeps the
    /// pill looking live.
    private func spendInput() {
        guard let input, !isInputSpent else { return }
        input.mute()
        isInputSpent = true
        level.reset()
    }

    private func dropSuccessor() {
        successor?.unit.stop()
        successor = nil
    }

    private func endSearch() {
        dropSuccessor()
        searchingSince = nil
        hadExtraTry = false
        searchTurn += 1
    }

    /// False once the search has taken too long: the old microphone stays if it
    /// works, else the session ends with what it captured. Released now: a dead
    /// microphone would still pin the headset's profile until `stop()`.
    ///
    /// - Parameter sparesNew: not before a successor just opened had its chance.
    private func mayGoOnSearching(sparesNew: Bool = false) -> Bool {
        let now = microphones.now()
        let since = searchingSince ?? now
        searchingSince = since
        if now - since <= microphones.patience { return true }
        if sparesNew, let successor, !successor.unit.isDelivering, now - successorSince <= microphones.firstBufferWait { return true }
        // Nothing but zeros so far, and still better than nothing: some
        // microphones send them whenever nobody speaks.
        if isInputSpent, let successor, successor.unit.isDelivering {
            handOver(to: successor)
            findMicrophone()   // it may be changing itself
            return false
        }
        endSearch()
        if isInputSpent {
            quiesce()
            interrupted = true
            level.reset()
        }
        return false
    }

    private func lookAgain(in delay: Double) {
        guard mayGoOnSearching(sparesNew: true) else { return }
        searchTurn += 1
        let turn = searchTurn
        let box = OwnerBox(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let owner = box.owner, owner.running, owner.searchTurn == turn, owner.mayGoOnSearching(sparesNew: true) else { return }
            owner.findMicrophone()
            // Still waiting for the same one: the search never goes on without a timer.
            if owner.searchTurn == turn { owner.lookAgain(in: owner.microphones.retryDelay) }
        }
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
