import Foundation

/// The prompt every image engine gets (covers looks and rating design §3.7):
/// the scene, the look, how the picture is laid out (a wide banner whose middle
/// square is the 56 pt row tile), and the lettering rule. The wording is the
/// experiments'. It carries the scene step's words, and nothing of the summary
/// or of the owner's comments.
public enum CoverPrompt {
    /// The prompt for a scene that isn't sensitive.
    public static func imagePrompt(for scene: CoverScene) -> String {
        [
            "A wide 16:9 picture that fills the whole frame. " + sentence(scene.scene),
            "Look: " + sentence(scene.look),
            "Composition: " + composition(for: scene.style),
            lettering(for: scene),
        ].joined(separator: "\n\n")
    }

    // MARK: - Composition

    static func composition(for style: CoverStyle) -> String {
        switch style {
        case .freeHand, .filmPoster, .brandWorld: return oneSubject
        case .oneSet, .oneSetWords: return set
        case .oneStory: return story
        }
    }

    private static let oneSubject = """
        one dominant subject, huge, in the dead centre, complete and well clear of the top and bottom edges, with \
        strong contrast between it and the background. Everything needed to understand the picture sits inside the \
        middle square; the left and right sides only continue the background. It must still read when the middle \
        square is shrunk to the size of a fingernail. The picture runs edge to edge: no border, frame, mat, white \
        margin or worn paper edge. No blood, no wounds.
        """

    private static let set = """
        the centre piece is a square as tall as the picture, in the dead centre, and holds the hero alone, huge and \
        complete, with strong contrast between it and its plain ground. It must still read when the centre piece is \
        shrunk to the size of a fingernail. The smaller pieces fill the space left and right of it, one thing in each, \
        whole and named at a glance. Draw each described thing once and add no other pieces. The outer pieces run off \
        the picture's edges: no outer border, frame, mat, white margin, scratches, worn corners or table around the \
        set. No blood, no wounds.
        """

    private static let story = """
        the first thing described is the hero: huge, in the dead centre, complete, filling the middle square of the \
        picture almost alone, with strong contrast between it and what is behind it. It must still read when the \
        middle square is shrunk to the size of a fingernail. The other things described are clearly smaller and \
        quieter, mostly left and right of the middle square, each one whole, separate, with air around it and named at \
        a glance. Draw each described thing once and add nothing else. The picture runs edge to edge: no border, \
        frame, mat, white margin, scratches or worn paper edge. No blood, no wounds.
        """

    // MARK: - Lettering

    static let noText = "No text, letters, numbers or signature anywhere. No realistic faces of real people."

    /// What may be read in the picture: a poster's title, one word per thing of
    /// the set, the letters of a real logo, or nothing.
    static func lettering(for scene: CoverScene) -> String {
        switch scene.style {
        case .freeHand, .oneSet, .oneStory:
            return noText
        case .brandWorld:
            return """
                The only lettering allowed is what is part of a real logo named above, drawn correctly. No other text, \
                captions or numbers anywhere. No realistic faces of real people.
                """
        case .filmPoster:
            guard let word = scene.word else { return noText }
            return """
                Lettering: exactly one word, \(word), spelled \(spelled(word)), in huge display capitals that belong to the \
                poster's style, centred under or across the subject and no wider than the middle half of the picture. No other \
                text anywhere: no credits, tagline, small print, numbers or signature. No realistic faces of real people.
                """
        case .oneSetWords:
            let labels = scene.topics.compactMap { topic in
                topic.word.map { "\($0) (\(spelled($0))) on \(topic.icon)" }
            }
            guard !labels.isEmpty else { return noText }
            return """
                Lettering: exactly \(labels.count) words, one for each thing, hand-lettered in the picture's own style as part \
                of its world (a tag, a ribbon, a carved plate, painted on the thing itself), each directly on or beside its \
                thing, small but easy to read: \(labels.joined(separator: "; ")). Spell them exactly like this. The word of the hero is the largest and sits \
                inside the middle square. No other text, letters, numbers or signature anywhere. No realistic faces of real \
                people.
                """
        }
    }

    /// "L-A-M-P": an image model spells a word right more often letter by letter.
    private static func spelled(_ word: String) -> String {
        word.map(String.init).joined(separator: "-")
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.last.map { ".!?".contains($0) } == true ? trimmed : trimmed + "."
    }
}
