import Foundation
import AVFoundation
import Accelerate
import KleothCore

/// Audio mixing and energy-envelope helpers for the validated mono-Scribe path.
///
/// The two captured channels (`mic.m4a` = You, `system.m4a` = Them) are mixed to
/// a single mono track for a 1× (correct-duration) Scribe request, while their
/// per-channel energy envelopes drive `ChannelAttribution.attribute` to label
/// each transcribed word You/Them (Scribe's diarization is only its prior).
///
/// All work is pure file IO over float32 PCM, so these helpers are safe to call
/// off the main actor. Unlike ``Recorder/combine(channel0:channel1:outputURL:)``,
/// which streams, `mixToMono` decodes each whole file into memory; `envelope`
/// reads in chunks.
public enum ChannelAudio {
    /// Errors thrown while mixing or probing channel audio.
    public enum AudioError: Error, Sendable, LocalizedError {
        case missingSourceFile(URL)
        case formatUnavailable
        case bufferAllocationFailed

        public var errorDescription: String? {
            switch self {
            case .missingSourceFile(let url): return "\(url.lastPathComponent) is missing."
            case .formatUnavailable: return "The sound has a format Kleoth can't use."
            case .bufferAllocationFailed: return "Not enough memory for the sound."
            }
        }
    }

    /// Mixes two sources down to a single peak-normalized mono AAC `.m4a`.
    ///
    /// Each source is decoded to mono float32, **resampled to a single common
    /// rate** (the higher of the two source rates), then summed sample-for-sample
    /// into one mono buffer (zero-padded to the longer source so the two stay
    /// aligned at the file start), peak-normalized to 0.97 when the summed peak
    /// exceeds it, and written as a 1-channel AAC file at that common rate. At
    /// least one source must exist. This is the file uploaded to Scribe (1× cost,
    /// correct duration). Returns `outputURL`.
    ///
    /// The common-rate step matters because the two channels are captured at
    /// independent clocks — `MicCapture` at the mic node's native rate,
    /// `SystemAudioTap` at the tap's native rate — which can differ (e.g. a
    /// 44.1 kHz Bluetooth mic vs a 48 kHz system tap). Summing per-sample without
    /// reconciling the rates would time-warp the slower/faster channel and make
    /// the mono file's duration (frames ÷ rate) wrong for it, corrupting both the
    /// duration Scribe/`AudioProbe` read and the word timestamps speaker
    /// attribution relies on. In practice both often resolve to 48 kHz.
    ///
    /// - Parameter bitRate: AAC encoder bit rate for the mixed output. Defaults
    ///   to ``AudioFormat/defaultBitRate`` (128 kbps) so the meeting path is
    ///   unchanged; the dictation path passes `DictationDefaults.captureBitRate`
    ///   (64 kbps) because this re-encode is what actually sets the size of the
    ///   file uploaded to Scribe.
    @discardableResult
    public static func mixToMono(
        channel0: URL,
        channel1: URL,
        outputURL: URL,
        bitRate: Int = AudioFormat.defaultBitRate
    ) throws -> URL {
        var mono0 = try decodeToMono(channel0)
        var mono1 = try decodeToMono(channel1)

        guard mono0 != nil || mono1 != nil else {
            throw AudioError.missingSourceFile(channel0)
        }

        // Reconcile the two independently-clocked channels onto one common rate
        // (the higher of the two, so the faster channel is never downsampled)
        // before summing sample-for-sample, then write the mono file at that rate.
        let maxRate = max(mono0?.format.sampleRate ?? 0, mono1?.format.sampleRate ?? 0)
        let targetRate = maxRate > 0 ? maxRate : AudioFormat.defaultSampleRate
        mono0 = try resample(mono0, toSampleRate: targetRate)
        mono1 = try resample(mono1, toSampleRate: targetRate)

        // Balance the two channels' loudness before summing so the (usually
        // quieter) mic isn't drowned out by system audio in the mono mix sent to
        // Scribe — the user-reported "mic much quieter" issue.
        normalizeLoudness(mono0)
        normalizeLoudness(mono1)

        let frames0 = mono0?.frameLength ?? 0
        let frames1 = mono1?.frameLength ?? 0
        let totalFrames = max(frames0, frames1)

        // Sum both channels into a single mono buffer, tracking the peak so we can
        // normalize if mixing pushed the signal past full scale.
        guard let monoFormat = AudioFormat.pcmFloat32(sampleRate: targetRate, channels: 1) else {
            throw AudioError.formatUnavailable
        }
        let settings = AudioFormat.aacSettings(sampleRate: targetRate, channels: 1, bitRate: bitRate)
        let outFile = try AVAudioFile(forWriting: outputURL, settings: settings)
        if totalFrames == 0 { return outputURL }

        guard let mixed = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: totalFrames),
              let mix = mixed.floatChannelData else {
            throw AudioError.bufferAllocationFailed
        }
        mixed.frameLength = totalFrames
        memset(mix[0], 0, Int(totalFrames) * MemoryLayout<Float>.size)

        var peak: Float = 0
        addChannel(mono0, into: mix[0], frames: totalFrames, peak: &peak)
        addChannel(mono1, into: mix[0], frames: totalFrames, peak: &peak)

        // Peak-normalize to 0.97 if the summed signal clipped.
        if peak > 0.97 {
            var gain = Float(0.97) / peak
            vDSP_vsmul(mix[0], 1, &gain, mix[0], 1, vDSP_Length(totalFrames))
        }

        // Write in capped chunks so the encoder never sees an unbounded buffer.
        let chunk: AVAudioFrameCount = 16384
        var offset: AVAudioFrameCount = 0
        while offset < totalFrames {
            let thisChunk = min(chunk, totalFrames - offset)
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: thisChunk),
                  let out = outBuffer.floatChannelData else {
                throw AudioError.bufferAllocationFailed
            }
            outBuffer.frameLength = thisChunk
            out[0].update(from: mix[0].advanced(by: Int(offset)), count: Int(thisChunk))
            try outFile.write(from: outBuffer)
            offset += thisChunk
        }

        return outputURL
    }

    /// Returns a per-hop RMS energy envelope of an audio file (one `Float` per
    /// window of `round(hopSeconds * sampleRate)` samples; the last hop may be
    /// shorter), of its first channel, as ``mixToMono(channel0:channel1:outputURL:bitRate:)``
    /// hears a stereo lane.
    ///
    /// These envelopes feed `ChannelAttribution.attribute`, which decides each
    /// word's speaker by the mic and system lanes' energy over its time span.
    /// A missing, empty or unreadable (header-only) file yields an empty
    /// envelope. Read in chunks: a two-hour stereo lane never sits in memory whole.
    public static func envelope(of url: URL, hopSeconds: Double) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url), file.length > 0 else {
            return []
        }
        let format = file.processingFormat
        let hop = max(1, Int((hopSeconds * format.sampleRate).rounded()))
        let chunkFrames = AVAudioFrameCount(hop * max(1, 65_536 / hop))
        guard format.commonFormat == .pcmFormatFloat32,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw AudioError.formatUnavailable
        }
        var envelope: [Float] = []
        envelope.reserveCapacity(Int(file.length) / hop + 1)
        // A hop can straddle two reads (a short read): its sum of squares so far.
        var partialSum: Float = 0
        var partialCount = 0
        func appendRMS(sumOfSquares: Float, count: Int) {
            let meanSquare = sumOfSquares / Float(count)
            envelope.append(meanSquare > 0 ? sqrt(meanSquare) : 0)
        }
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunkFrames)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            let samples = data[0]
            var start = 0
            if partialCount > 0 {
                let take = min(hop - partialCount, frames)
                var sum: Float = 0
                vDSP_svesq(samples, 1, &sum, vDSP_Length(take))
                partialSum += sum
                partialCount += take
                start = take
                if partialCount == hop {
                    appendRMS(sumOfSquares: partialSum, count: hop)
                    partialSum = 0
                    partialCount = 0
                }
            }
            while start + hop <= frames {
                var meanSquare: Float = 0
                vDSP_measqv(samples.advanced(by: start), 1, &meanSquare, vDSP_Length(hop))
                envelope.append(meanSquare > 0 ? sqrt(meanSquare) : 0)
                start += hop
            }
            if start < frames {
                vDSP_svesq(samples.advanced(by: start), 1, &partialSum, vDSP_Length(frames - start))
                partialCount = frames - start
            }
        }
        // The last hop may be shorter than the others.
        if partialCount > 0 { appendRMS(sumOfSquares: partialSum, count: partialCount) }
        return envelope
    }

    // MARK: - Helpers

    /// Scales a mono buffer **in place** toward a target RMS loudness, so two
    /// channels captured at very different levels — typically a quiet mic vs loud
    /// system audio — are balanced before they are summed/combined. Without this,
    /// a plain sum buries the mic user's voice, which both hurts Scribe's
    /// recognition of "You" and makes playback lopsided.
    ///
    /// Near-silent channels (RMS below `noiseFloor`) are left untouched so a
    /// genuinely silent channel isn't amplified into noise, and the boost is
    /// capped at `maxGain` for the same reason. No-op for a `nil` buffer. Speaker
    /// attribution is unaffected: it reads energy from the original per-channel
    /// files, never from a normalized buffer. (This is the native AVFoundation/
    /// Accelerate equivalent of an ffmpeg loudness pass — no external binary.)
    static func normalizeLoudness(_ buffer: AVAudioPCMBuffer?) {
        guard let buffer, let data = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        // `sqrt(vDSP_measqv)` IS the RMS: `vDSP_measqv` returns the MEAN of
        // squares (`vDSP_svesq` is the sum-of-squares variant), so no divide-by-N
        // is missing here — a known reviewer false positive; do not "fix".
        var meanSquare: Float = 0
        vDSP_measqv(data[0], 1, &meanSquare, vDSP_Length(count))
        let rms = meanSquare > 0 ? sqrt(meanSquare) : 0
        guard let gain = loudnessGain(rms: rms) else { return }
        apply(gain: gain, to: data[0], count: count)
    }

    /// The gain ``normalizeLoudness(_:)`` gives a channel of this RMS, or nil
    /// to leave it untouched (near-silent, or already at the target). Shared
    /// with the streamed combine (`MonoLaneReader`), which measures a whole
    /// lane chunk by chunk before it applies one gain.
    static func loudnessGain(
        rms: Float,
        targetRMS: Float = 0.12,
        maxGain: Float = 16,
        noiseFloor: Float = 0.0008
    ) -> Float? {
        guard rms > noiseFloor else { return nil }
        let gain = min(targetRMS / rms, maxGain)
        guard gain.isFinite, gain > 0, gain != 1 else { return nil }
        return gain
    }

    /// Scales `count` samples by `gain`, then clamps them to ±0.97.
    static func apply(gain: Float, to samples: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var gain = gain
        vDSP_vsmul(samples, 1, &gain, samples, 1, vDSP_Length(count))

        // Hard ceiling after the gain stage: an RMS-derived gain says nothing
        // about peaks, and a quiet-but-spiky mic can be pushed well past full
        // scale (a live probe showed peaks at 6.1× full scale hard-clipping at
        // the DAC). Clamping momentarily distorts gained transients (keyboard
        // thumps) — accepted; a real limiter is out of scope.
        var lo: Float = -0.97
        var hi: Float = 0.97
        vDSP_vclip(samples, 1, &lo, &hi, samples, 1, vDSP_Length(count))
    }

    /// Adds `source`'s mono samples into `destination` (sized `frames`), updating
    /// `peak` with the running absolute maximum. Frames past the source's end are
    /// left untouched (the destination is pre-zeroed).
    private static func addChannel(
        _ source: AVAudioPCMBuffer?,
        into destination: UnsafeMutablePointer<Float>,
        frames: AVAudioFrameCount,
        peak: inout Float
    ) {
        guard let source, let src = source.floatChannelData else { return }
        let count = Int(min(frames, source.frameLength))
        guard count > 0 else { return }
        vDSP_vadd(destination, 1, src[0], 1, destination, 1, vDSP_Length(count))
        var localPeak: Float = 0
        vDSP_maxmgv(destination, 1, &localPeak, vDSP_Length(count))
        peak = max(peak, localPeak)
    }

    /// Returns `buffer` resampled to `toSampleRate` (mono float32), or `buffer`
    /// unchanged when it is already at that rate (or is `nil`). Used to put the
    /// two independently-clocked channels on a common timebase before they are
    /// summed sample-for-sample in `mixToMono`.
    ///
    /// Sample-rate conversion changes the frame count, so this uses
    /// `AVAudioConverter`'s pull-based form (the one-shot `convert(to:from:)`
    /// throws for sample-rate conversion). The whole input buffer is already in
    /// memory, so it is supplied in a single pull and `.endOfStream` thereafter.
    private static func resample(
        _ buffer: AVAudioPCMBuffer?,
        toSampleRate target: Double
    ) throws -> AVAudioPCMBuffer? {
        guard let buffer else { return nil }
        let sourceFormat = buffer.format
        // Float comparison is exact here: both rates come from concrete audio
        // formats, and equal rates should skip conversion entirely.
        if sourceFormat.sampleRate == target { return buffer }

        guard let targetFormat = AudioFormat.pcmFloat32(sampleRate: target, channels: 1),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw AudioError.formatUnavailable
        }

        // Output frame count scales with the rate ratio; round up and add a small
        // margin so the resampler is never starved of output capacity.
        let ratio = target / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw AudioError.bufferAllocationFailed
        }

        // The converter's input block is typed `@Sendable`, so the "already
        // supplied" state is held in a box rather than a captured `var`. The
        // block is in fact pulled synchronously on this thread (no real
        // concurrency), and the whole buffer is handed over in one pull.
        let pending = ConsumableBuffer(buffer)
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            guard let next = pending.take() else {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return next
        }

        if let conversionError { throw conversionError }
        guard status != .error else { throw AudioError.formatUnavailable }
        return output
    }

    /// A one-shot holder for the single input buffer handed to an
    /// `AVAudioConverter` pull block: ``take()`` returns the buffer on the first
    /// call and `nil` after. `@unchecked Sendable` is sound because the block
    /// that drains it is pulled synchronously on a single thread during one
    /// `convert(to:error:withInputFrom:)` call.
    private final class ConsumableBuffer: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }

    /// Reads the whole file and converts it to a single mono float32 buffer, or
    /// returns `nil` if the file does not exist. A stereo file keeps its LEFT
    /// channel only (`AVAudioConverter`'s default, `downmix` off; probed), where
    /// `Recorder.combine` averages both: the Scribe mix and the envelopes of a
    /// stereo `system.m4a` hear its left channel.
    private static func decodeToMono(_ url: URL) throws -> AVAudioPCMBuffer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // A capture whose every write failed leaves a header-only file that exists and
        // cannot be opened: the same as a channel that is not there.
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sourceFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        if frameCount == 0 { return nil }

        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
            throw AudioError.bufferAllocationFailed
        }
        try file.read(into: sourceBuffer)

        // Already mono float32? Use as-is.
        if sourceFormat.channelCount == 1, sourceFormat.commonFormat == .pcmFormatFloat32 {
            return sourceBuffer
        }

        guard let monoFormat = AudioFormat.pcmFloat32(sampleRate: sourceFormat.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: sourceFormat, to: monoFormat) else {
            throw AudioError.formatUnavailable
        }
        guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: sourceBuffer.frameLength) else {
            throw AudioError.bufferAllocationFailed
        }
        // Same sample rate, so the one-shot converter consumes the whole buffer.
        try converter.convert(to: monoBuffer, from: sourceBuffer)
        return monoBuffer
    }
}
