/// What the menu bar icon shows.
public struct MenuBarIcon: Sendable, Hashable {
    public let isRecording: Bool
    public let isWorking: Bool
    public let hasFailed: Bool

    /// A recording comes before everything: nothing else is said then.
    public init(isRecording: Bool, isWorking: Bool, hasFailed: Bool) {
        self.isRecording = isRecording
        self.isWorking = isWorking && !isRecording
        self.hasFailed = hasFailed && !isRecording
    }

    /// The one place that decides what the dot counts: every failure nobody dismissed, however old. The notes, not the state: a
    /// meeting whose second transcription failed is ready, and ✕ on that note takes the dot away.
    public static func counts(_ condition: MeetingCondition) -> Bool {
        condition.notes.contains { $0.kind == .failure || $0.kind == .notSent }
    }
}
