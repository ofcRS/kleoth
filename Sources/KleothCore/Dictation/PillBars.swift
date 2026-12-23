import Foundation

/// Heights of the pill's listening bars, 0…1 of the free height. `time` nil =
/// Reduce Motion: the bars follow the voice and nothing moves by itself.
public enum PillBars {
    /// Bell-shaped: the middle bars move most.
    public static func weight(_ index: Int, of count: Int) -> Double {
        let x = (Double(index) - Double(count - 1) / 2) / (Double(count) / 2)
        return 0.35 + 0.65 * exp(-2.2 * x * x)
    }

    /// `level` is the microphone's, 0…1; one that isn't a number is silence.
    public static func listening(_ index: Int, of count: Int, level: Double, time: TimeInterval?) -> Double {
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        // Organic drift: two slow sines per bar, small enough that silence is a
        // soft shimmer and speech is clearly the mic. Without a time, its middle.
        let drift = time.map {
            0.5 + 0.5 * sin($0 * 2.1 + Double(index) * 0.8) * sin($0 * 0.9 + Double(index) * 0.35)
        } ?? 0.5
        let floor = 0.06 + 0.10 * drift
        return floor + (1 - floor) * clamped * weight(index, of: count) * (0.8 + 0.2 * drift)
    }
}
