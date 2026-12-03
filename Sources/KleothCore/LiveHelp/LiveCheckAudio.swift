import Foundation

/// Sample math for the tail, on plain arrays (design §3.2).
public enum LiveCheckAudio {
    /// The tail's sample rate: what Scribe needs for speech, at a third of
    /// the system lane's memory.
    public static let sampleRate = 16_000.0

    /// Per-hop RMS of `samples`, the in-memory twin of
    /// `ChannelAudio.envelope(of:hopSeconds:)` that `ChannelAttribution` reads
    /// (the last hop may be shorter).
    public static func envelope(_ samples: [Float], sampleRate: Double = sampleRate, hopSeconds: Double) -> [Float] {
        let hop = max(1, Int((hopSeconds * sampleRate).rounded()))
        guard !samples.isEmpty else { return [] }
        var out: [Float] = []
        out.reserveCapacity(samples.count / hop + 1)
        samples.withUnsafeBufferPointer { buffer in
            var start = 0
            while start < buffer.count {
                let end = min(start + hop, buffer.count)
                var sum: Float = 0
                for i in start..<end { sum += buffer[i] * buffer[i] }
                out.append((sum / Float(end - start)).squareRoot())
                start = end
            }
        }
        return out
    }

    /// The RMS of the whole span (the mix's loudness gain). Never the speech
    /// test: one quiet sentence in minutes of silence averages below any floor
    /// (`LiveTailTranscriber.isVoiced` judges per hop).
    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for value in samples { sum += value * value }
        return (sum / Float(samples.count)).squareRoot()
    }
}
