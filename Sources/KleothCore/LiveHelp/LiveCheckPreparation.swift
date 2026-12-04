import Foundation

/// Preparing the meeting's thread when the recording starts (live-check
/// design §11), the pure parts: when it starts, and how much there is to
/// prepare from.
public enum LiveCheckPreparation {
    /// The preparation starts this long after the recording does. A meeting
    /// stopped sooner (a start by mistake, a test) makes no thread, and the
    /// call app has had time to name the meeting in its window title. A
    /// press before then starts the thread itself, as without preparation.
    public static let delaySeconds: TimeInterval = 20

    /// A press that comes in while the preparation runs waits for it (its
    /// message would wait behind it in t3 anyway) until the run is this old:
    /// the agent is asked to take about 60 s. Past that the press starts a
    /// thread of its own, as without preparation (≈ 50 s to a first answer),
    /// and the preparation's thread is listed when it comes back, never used.
    public static let patienceSeconds: TimeInterval = 90

    /// What the preparation has to go on.
    public enum Topic: Sendable, Equatable {
        /// A real title, or an invite with notes or attendees: read up on it.
        case meeting
        /// Only the user's own notes file: read it, list the threads, no more.
        case notesOnly
        /// Nothing: list the threads and stop. The thread is still warm.
        case none
    }

    public static func topic(of meeting: LiveCheckMeeting) -> Topic {
        let notes = meeting.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let attendees = meeting.attendees.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !isGenericTitle(meeting.title, app: meeting.app) || !notes.isEmpty || attendees { return .meeting }
        let context = meeting.contextFileText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return context.isEmpty ? .none : .notesOnly
    }

    /// Titles that say nothing about a meeting: what Kleoth names a meeting
    /// without a calendar event ("Meeting", "Zoom call"), a call app's own
    /// window title, a bare Google Meet code.
    static let genericTitles: Set<String> = [
        "", "meeting", "call", "untitled", "new meeting", "my meeting", "personal meeting room",
        "zoom", "zoom meeting", "zoom call", "zoom workplace", "google meet", "meet", "microsoft teams", "teams",
        "teams meeting", "teams call", "facetime", "slack", "slack huddle", "huddle", "webex", "webex meeting",
        "discord", "skype", "telegram", "whatsapp",
    ]

    public static func isGenericTitle(_ title: String, app: String?) -> Bool {
        let plain = normalized(title)
        if genericTitles.contains(plain) { return true }
        if let app = app.map(normalized), !app.isEmpty, [app, app + " call", app + " meeting"].contains(plain) { return true }
        // "abc-defg-hij", or "Meet - abc-defg-hij" (a Meet tab's title).
        let code = plain.hasPrefix("meet ") ? String(plain.dropFirst(5)) : plain
        return code.range(of: "^[a-z]{3}-[a-z]{4}-[a-z]{3}$", options: .regularExpression) != nil
    }

    /// Lowercased, dashes and punctuation at the ends and between words
    /// made spaces, whitespace collapsed (Meet codes keep their dashes).
    static func normalized(_ text: String) -> String {
        let lower = text.lowercased()
            .replacingOccurrences(of: " – ", with: " ").replacingOccurrences(of: " — ", with: " ")
            .replacingOccurrences(of: " - ", with: " ").replacingOccurrences(of: ":", with: " ")
        let words = lower.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
        }
        return words.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
