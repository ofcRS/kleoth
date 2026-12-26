import Foundation

/// The texts of the menu bar window and its icon.
public enum MenuText {
    public static let recordMeeting = "Record Meeting", dictate = "Dictate", recordScreen = "Record Screen", stop = "Stop"
    public static let settings = "Settings…", quit = "Quit"
    public static let dictationOff = "Dictation is off."

    // MARK: - Recording

    public static let recordingScreen = "Recording the screen", saving = "Saving…"
    /// For VoiceOver.
    public static let stopScreen = "Stop recording the screen"

    // MARK: - Next

    public static let next = "Next", record = "Record", less = "Show Less"
    public static func more(_ count: Int) -> String { "\(count) more today" }

    /// Rounded up, so the last seconds are "in 1 minute".
    public static func when(start: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let clock = time(start, calendar: calendar, locale: locale)
        guard start > now else { return "Now, since \(clock)" }
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes < 60 else { return clock }
        return "\(clock), in \(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }

    // MARK: - Latest

    public static let latest = "Latest"
    public static let copy = "Copy", copied = "Copied", showInFinder = "Show in Finder", copyPath = "Copy Path"
    public static let dictation = "Dictation", dictationFailed = "Dictation not transcribed"

    /// "Today, 13:30", "22 December, 13:30".
    public static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        "\(DayTitle(now: now, calendar: calendar, locale: locale, weekday: "").text(date)), \(time(date, calendar: calendar, locale: locale))"
    }

    public static func dictated(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = DayTitle(now: now, calendar: calendar, locale: locale, weekday: "")
        return "Dictated \(days.relative(date)?.lowercased() ?? days.date(date)), \(time(date, calendar: calendar, locale: locale))"
    }

    public static func tasksForYou(_ count: Int) -> String { "\(count) \(count == 1 ? "task" : "tasks") for you" }

    public static func screenRecording(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "Screen recording" }
        return "Screen recording, \(ClockTime.text(seconds))"
    }

    // MARK: - Notices

    public static let accessibility = "Dictation needs Accessibility.", allow = "Allow…", showNow = "Show Now", update = "Update", dismiss = "Dismiss"
    public static func pillHidden(until: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        "The pill is hidden until \(time(until, calendar: calendar, locale: locale))."
    }
    public static func updateAvailable(_ version: String) -> String { "Kleoth \(version) is available." }
    public static func updateWaits(_ version: String, for work: String?) -> String {
        "Kleoth \(version) installs after \(work ?? "the current job"), then reopens."
    }

    // MARK: - Icon

    /// For VoiceOver.
    public static func icon(_ icon: MenuBarIcon) -> String {
        ["Kleoth", icon.isRecording ? "recording" : nil, icon.isWorking ? "working" : nil, icon.hasFailed ? "something failed" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    static func time(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }
}
