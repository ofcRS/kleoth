/// Which cards a meeting's page has and where. What runs now is a line of its
/// own and no card.
public enum MeetingPageCards {
    public enum Card: Sendable, Equatable {
        case note(MeetingNote)
        /// `hasHeading`: false under a card that says what failed.
        case notTranscribed(hasHeading: Bool, hasSound: Bool)
        case noSummary
    }

    /// `hasSound`: also sound that a crash left unfinished.
    public static func underFacts(_ condition: MeetingCondition, transcript: MeetingPageCommands.Part, hasSound: Bool) -> [Card] {
        var cards = condition.notes.filter { transcript == .missing || !isAboutSound($0) }.map(Card.note)
        if transcript == .missing {
            if !condition.state.isWorking, condition.state != .recording {
                var hasHeading = true
                if case .failed = condition.state { hasHeading = false }
                cards.append(.notTranscribed(hasHeading: hasHeading, hasSound: hasSound))
            }
        } else if condition.state == .noSummary, transcript != .empty, transcript != .unreadable {
            cards.append(.noSummary)
        }
        return cards
    }

    /// The microphone that is missing, a side that is damaged.
    public static func aboveTranscript(_ condition: MeetingCondition, transcript: MeetingPageCommands.Part) -> [Card] {
        transcript == .missing ? [] : condition.notes.filter(isAboutSound).map(Card.note)
    }

    private static func isAboutSound(_ note: MeetingNote) -> Bool {
        note.kind == .missingMicrophone || note.kind == .damagedLane
    }
}
