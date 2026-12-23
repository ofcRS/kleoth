import Foundation

/// What Copy Tasks and Copy Transcript put on the clipboard.
public enum MeetingCopyText {
    /// "- [x] Send the draft to Ines (You, Friday)"; no box when the ticks can't
    /// be read (`isDone` is nil).
    public static func tasks(_ items: [ActionItem], userNames: Set<String>, isDone: (ActionItem) -> Bool?) -> String {
        items.compactMap { item in
            let task = AfterMeetingText.line(item.task)
            guard !task.isEmpty else { return nil }
            let owner: String
            switch MeetingPageFacts.owner(item.owner, userNames: userNames) {
            case .you: owner = MeetingText.you
            case .nobody: owner = MeetingText.noOwner
            case .named(let name): owner = name
            }
            let box = isDone(item).map { $0 ? "[x] " : "[ ] " } ?? ""
            let facts = [owner, MeetingPageFacts.due(item.due)].compactMap { $0 }.joined(separator: ", ")
            return "- \(box)\(task) (\(facts))"
        }.joined(separator: "\n")
    }

    /// "[0:04] Ines: Good morning.", one line per turn.
    public static func transcript(_ transcript: Transcript) -> String {
        transcript.utterances.compactMap { turn in
            let words = AfterMeetingText.line(turn.text)
            guard !words.isEmpty else { return nil }
            let time = turn.start.map { "[\(ClockTime.text($0))] " } ?? ""
            return "\(time)\(SpeakerDisplay.name(id: turn.speakerId, name: turn.speakerName)): \(words)"
        }.joined(separator: "\n")
    }
}
