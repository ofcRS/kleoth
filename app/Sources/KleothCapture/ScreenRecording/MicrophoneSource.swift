import AVFoundation
import Foundation
import KleothCore
import os

/// The microphone lane of a screen recording: a ``MicrophoneFeed`` whose blocks
/// are converted to 48 kHz float and written into the mic ring at the position
/// their host time implies (design §4.1, §4.2).
///
/// Why a microphone of its own rather than `SCStreamConfiguration.captureMicrophone`
/// (15.0): those buffers arrive with a different format description **on an
/// independent clock** that has to be offset by hand, and feeding both
/// ScreenCaptureKit audio types into one writer input corrupts the container —
/// which is the exact class of problem this design removes. It would also leave
/// the 14.4 floor on a second code path. Host time is the same clock as the
/// video PTS, on every OS version. A meeting and a dictation may have the same
/// device open meanwhile.
///
/// Format: converted to 48 kHz Float32 **interleaved** at `min(sourceChannels, 2)`
/// channels. A mono source stays mono here and is duplicated into both ring
/// channels by `AudioRing` — deliberately, because `AVAudioConverter`'s own
/// 1 → 2 channel mapping is not reliably a duplication, and a 16 kHz mono
/// Bluetooth HFP mic is the common case (72cca9a).
///
/// **Threading:** `start` and `stop` come from one thread; the microphone's
/// queue converts a block and copies it onto the audio queue, which alone
/// touches the ring. `@unchecked Sendable` on that argument.
final class MicrophoneSource: @unchecked Sendable {
    private static let log = Logger(subsystem: "dev.kleoth", category: "ScreenRecording")
    /// 64 ms of a 16 kHz headset. The mix is read 250 ms behind, and a block has
    /// to be in the ring by then, its own length and the device's latency included.
    private static let blockFrames: AVAudioFrameCount = 1024

    private let feed: MicrophoneFeed
    private let onStarted: @Sendable () -> Void
    /// The user's microphone pick (a device UID) or nil for the system input.
    private let inputDeviceId: String?
    /// Meter for the pill: the RMS of the most recent converted block, stored
    /// on the microphone's queue and read from the main actor without a hop. See
    /// ``LevelWord`` for the (deliberate, benign) race that buys.
    let level = LevelWord()

    init(
        audioQueue: DispatchQueue,
        rings: AudioRingBox,
        clock: HostClockMath,
        sampleRate: Double,
        inputDeviceId: String? = nil,
        microphones: Microphones = .forRecording,
        onStarted: @escaping @Sendable () -> Void,
        onLost: @escaping @Sendable (String) -> Void
    ) {
        self.inputDeviceId = inputDeviceId
        self.onStarted = onStarted
        let level = level
        feed = MicrophoneFeed(microphones: microphones, blockFrames: Self.blockFrames, makeHandler: { format in
            guard let converter = Converter(from: format, sampleRate: sampleRate, bufferSize: Self.blockFrames) else {
                throw DictationCaptureError.noInputDevice
            }
            return { buffer, moment in
                guard let block = converter.convert(buffer) else { return }
                // Measured on the converted block, and not on what reaches the
                // movie: the bar is live before the first video frame.
                block.withUnsafeBufferPointer { samples in
                    if let base = samples.baseAddress { level.storeRMS(of: base, count: samples.count) }
                }
                // The §4.5 clap-test knob; the device's latency is off already.
                let hostTime = AVAudioTime.hostTime(forSeconds: max(0, moment - ScreenRecordingDefaults.micOffsetCompensation))
                audioQueue.async {
                    guard let origin = rings.origin else { return }
                    let position = clock.samplePosition(hostTime: hostTime, origin: origin, sampleRate: sampleRate)
                    block.withUnsafeBufferPointer {
                        rings.writeMic($0, channels: converter.channels, at: position)
                    }
                }
            }
        }, report: { report in
            switch report {
            case .quiet: level.reset()   // a held-over RMS would show a live mic across the gap
            case .silence: break         // nothing written reads as silence
            case .lost(let reason):
                Self.log.error("screen recording microphone lost: \(reason, privacy: .public)")
                onLost(reason)
            case .back: onStarted()
            }
        })
    }

    /// Opens the input and starts feeding the mic ring. A device that changes or
    /// goes away meanwhile leaves a stretch of silence the summary reports as a
    /// `MicGap`; it never ends the recording.
    ///
    /// - Throws: when there is no input device or none starts. A caller that
    ///   wants a mic-less recording simply does not call this.
    func start() throws {
        try feed.start(inputDeviceId)
        onStarted()
    }

    func stop() {
        feed.stop()
        // A stale RMS reads as a live mic.
        level.reset()
    }

    // MARK: - Conversion

    /// A converter from the device's own format to interleaved Float32 at the
    /// mix rate, with a scratch buffer sized once, up front.
    private final class Converter: @unchecked Sendable {
        let converter: AVAudioConverter
        let scratch: AVAudioPCMBuffer
        let channels: Int
        let ratio: Double
        /// Set for a microphone wider than two channels (a MacBook's array can
        /// report three): it is averaged to mono before the converter, which
        /// would otherwise answer with silence — see ``MonoDownmix``.
        let downmix: MonoDownmix?

        init?(from source: AVAudioFormat, sampleRate: Double, bufferSize: AVAudioFrameCount) {
            var feed = source
            if MonoDownmix.isNeeded(for: source) {
                guard let mix = MonoDownmix(source: source, bufferSize: bufferSize) else { return nil }
                downmix = mix
                feed = mix.format
            } else {
                downmix = nil
            }
            let channelCount = min(Int(feed.channelCount), Int(ScreenRecordingDefaults.audioChannels))
            guard channelCount > 0,
                  let target = AVAudioFormat(
                      commonFormat: .pcmFormatFloat32,
                      sampleRate: sampleRate,
                      channels: AVAudioChannelCount(channelCount),
                      interleaved: true
                  ),
                  let converter = AVAudioConverter(from: feed, to: target)
            else { return nil }
            let ratio = sampleRate / max(feed.sampleRate, 1)
            let capacity = AVAudioFrameCount((Double(bufferSize) * 4 * ratio).rounded(.up)) + 1024
            guard let scratch = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
            self.converter = converter
            self.scratch = scratch
            self.channels = channelCount
            self.ratio = ratio
        }

        /// The block at the mix rate, interleaved; nil when there is none.
        func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
            var input = buffer
            if let downmix {
                guard let mono = downmix.mix(buffer), mono.frameLength > 0 else { return nil }
                input = mono
            }
            let source = ConsumableBuffer(input)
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
            guard status != .error, error == nil else { return nil }
            let frames = Int(scratch.frameLength)
            guard frames > 0, let samples = scratch.floatChannelData else { return nil }
            return [Float](UnsafeBufferPointer(start: samples[0], count: frames * channels))
        }
    }

    /// Hands one tap buffer to `convert` exactly once — the `TapWriter`
    /// idiom (`AudioFormat.swift:216-226`).
    private final class ConsumableBuffer: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }
}
