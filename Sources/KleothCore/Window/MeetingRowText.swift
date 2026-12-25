import Foundation

/// The words of a row in the window's list.
public enum MeetingRowText {
    /// "13:30 · 42 min · Wren, Ines +2", without what isn't known.
    public static func line(time: String?, seconds: Double?, people: [String]) -> String {
        let names = people.prefix(2).joined(separator: ", ") + (people.count > 2 ? " +\(people.count - 2)" : "")
        return [time, length(seconds).map(LengthText.short), names.isEmpty ? nil : names].compactMap { $0 }.joined(separator: " · ")
    }

    /// Everything a row says, for VoiceOver.
    public struct Spoken: Sendable {
        public var title: String, state: String?, day: String, time: String?, seconds: Double?, people: [String], tasks: Int
        /// The after-meeting actions that failed here.
        public var failedActions: [String]
        /// Where the search found its words, and the words around them.
        public var found: String?

        public init(title: String, state: String?, day: String, time: String?, seconds: Double?, people: [String], tasks: Int,
                    failedActions: [String] = [], found: String? = nil) {
            self.title = title
            self.state = state
            self.day = day
            self.time = time
            self.seconds = seconds
            self.people = people
            self.tasks = tasks
            self.failedActions = failedActions
            self.found = found
        }
    }

    public static func spoken(_ row: Spoken) -> String {
        let others = row.people.count - 2
        let people = row.people.prefix(2).joined(separator: ", ") + (others > 0 ? " and \(others) \(others == 1 ? "other" : "others")" : "")
        return [
            row.title, row.state, row.day, row.time, length(row.seconds).map(LengthText.spoken), people.isEmpty ? nil : people,
            row.tasks > 0 ? "\(row.tasks) \(row.tasks == 1 ? "task" : "tasks") for you" : nil,
            row.failedActions.isEmpty ? nil : "Failed after the meeting: \(row.failedActions.joined(separator: ", "))",
            row.found.map { "Found in \($0)" },
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private static func length(_ seconds: Double?) -> Double? { seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
}
