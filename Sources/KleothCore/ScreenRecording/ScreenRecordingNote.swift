import Foundation

/// What was odd about a screen recording, in sentences. Kept with it (`ScreenRecordingRecord.note`) and shown on its page.
public enum ScreenRecordingNote {
    public static let recovered = "Recovered after Kleoth quit."

    /// `microphoneLostAt`: seconds from the start to where it went for good. Nil when there is nothing to say.
    public static func text(_ summary: ScreenRecordingSummary, microphoneDenied: Bool, microphoneLostAt: TimeInterval?) -> String? {
        let notes = [stop(summary.stopReason), microphone(summary, denied: microphoneDenied, lostAt: microphoneLostAt)].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private static func stop(_ reason: ScreenRecordingStopReason) -> String? {
        switch reason {
        case .systemStoppedStream: "macOS stopped the recording: the display went away, or sharing was stopped."
        case .displayLost: "The display was disconnected, and the recording stopped."
        case .user, .quit, .writerFailed: nil
        }
    }

    private static func microphone(_ summary: ScreenRecordingSummary, denied: Bool, lostAt: TimeInterval?) -> String? {
        if denied { return "Without a microphone: not allowed in macOS." }
        if let lostAt { return "The microphone dropped out at \(ClockTime.text(lostAt))." }
        guard summary.micCaptured else { return "Without a microphone." }
        let gap = summary.micGaps.filter { $0.duration >= ScreenRecordingDefaults.micGapReportThreshold }.max { $0.duration < $1.duration }
        return gap.map { "The microphone was gone for \(String(format: "%.1f", $0.duration)) s at \(ClockTime.text($0.at))." }
    }

    /// Why a recording didn't start or left no file; nil for what only the pill says.
    public static func failure(_ failure: ScreenRecordingFailure) -> String? {
        switch failure {
        case .permissionStale: "Quit and reopen Kleoth to record the screen."
        case .permissionNeeded: "Screen Recording isn't allowed."
        case .diskFull: "Not enough free disk space."
        case .nothingCaptured: "Nothing was recorded."
        case .noDisplay: "That display is no longer available."
        case .outputUnwritable, .captureFailed, .writerFailed: "The screen recording failed."
        case .alreadyActive: nil
        }
    }

    public static let savingTooLong = "Saving took too long. Kleoth looks at the file when it opens again."
}
