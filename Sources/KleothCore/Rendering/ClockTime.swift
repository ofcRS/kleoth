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

    /// "4 minutes 5 seconds": the same moment for VoiceOver.
    public static func spoken(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        let parts = [(total / 3600, "hour"), ((total % 3600) / 60, "minute"), (total % 60, "second")]
            .filter { $0.0 > 0 }.map { "\($0) \($1)\($0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")
    }
}

/// How long a recording is, as every window writes it: "47s", "1m 03s", and
/// from an hour on "1h 10m".
public enum LengthText {
    /// Rounded to the second; negative or not a length is "0s".
    public static func text(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded()) ?? 0)
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        return minutes < 60 ? String(format: "%dm %02ds", minutes, total % 60) : String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    /// For a row: "35 s", "42 min", "1 h 04 min".
    public static func short(_ seconds: Double) -> String {
        let (hours, minutes, rest) = rounded(seconds)
        if hours > 0 { return String(format: "%d h %02d min", hours, minutes) }
        return minutes > 0 ? "\(minutes) min" : "\(rest) s"
    }

    /// The same for VoiceOver: "42 minutes", "1 hour 4 minutes".
    public static func spoken(_ seconds: Double) -> String {
        let (hours, minutes, rest) = rounded(seconds)
        let parts = [(hours, "hour"), (minutes, "minute"), (rest, "second")]
            .filter { $0.0 > 0 }.map { "\($0) \($1)\($0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")
    }

    /// To the minute from a minute on, and never to nothing.
    private static func rounded(_ seconds: Double) -> (hours: Int, minutes: Int, seconds: Int) {
        guard seconds.isFinite, seconds > 0 else { return (0, 0, 0) }
        let short = max(1, seconds.rounded())
        guard short >= 60 else { return (0, 0, Int(short)) }
        let minutes = Int(exactly: (seconds / 60).rounded()) ?? 0
        return (minutes / 60, minutes % 60, 0)
    }
}
