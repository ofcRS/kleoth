import Foundation

/// What the menu bar window shows under Latest. Every list is newest first.
public enum MenuLatest {
    public static let meetingsShown = 3

    /// The newest three. A failure in an older one takes the third place: else nothing here explains the icon's dot.
    public static func meetings<Meeting>(_ all: [Meeting], hasFailed: (Meeting) -> Bool) -> [Meeting] {
        let newest = Array(all.prefix(meetingsShown))
        guard all.count > meetingsShown, !newest.contains(where: hasFailed),
              let failed = all.dropFirst(meetingsShown).first(where: hasFailed) else { return newest }
        return newest.dropLast() + [failed]
    }

    /// Whether the last screen recording is newer than the third meeting.
    public static func showsRecording(_ recorded: Date, meetings starts: [Date?]) -> Bool {
        guard starts.count >= meetingsShown, let third = starts[meetingsShown - 1] else { return true }
        return recorded > third
    }

    /// The last dictation's row.
    public struct Dictation: Sendable, Equatable {
        public var title: String
        public var line: String?
        public var canCopy: Bool
    }

    /// The one place that decides whether its words can be seen: the screen may be shared while something records.
    public static func showsWords(isRecording: Bool) -> Bool { !isRecording }

    public static func dictation(_ entry: DictationLogEntry, isRecording: Bool, now: Date = Date(), calendar: Calendar = .current,
                                 locale: Locale = .current) -> Dictation {
        let when = entry.date.map { MenuText.dictated($0, now: now, calendar: calendar, locale: locale) }
        guard !entry.isPending else { return Dictation(title: MenuText.dictationFailed, line: when, canCopy: false) }
        let hasWords = !(entry.polishedText + entry.rawText).allSatisfy(\.isWhitespace)
        guard showsWords(isRecording: isRecording) else {
            return Dictation(title: when ?? MenuText.dictation, line: nil, canCopy: hasWords)
        }
        return Dictation(title: DictationListing.preview(entry), line: when, canCopy: hasWords)
    }
}
