/// What the sidebar of Kleoth's window leads to.
public enum WindowSection: Sendable, Hashable {
    case meetings, dictations, screenRecordings
    /// Meetings without a transcript.
    case notTranscribed
    /// Meetings of one series, by `calendar_series_key`.
    case repeating(String)

    /// Whether it is the list of meetings, whole or in part.
    public var listsMeetings: Bool {
        switch self {
        case .meetings, .notTranscribed, .repeating: return true
        case .dictations, .screenRecordings: return false
        }
    }
}
