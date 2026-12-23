import Foundation

/// A position in a recording, as every window writes it: "4:05", "1:02:05".
/// (`ElapsedFormatter` is the pill's running clock, with a fixed width.)
public enum ClockTime {
    /// Rounded down; negative or not a time is "0:00".
    public static func text(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
