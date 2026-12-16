import Testing
@testable import KleothCore

/// The image prompt (covers looks and rating design §3.7): the scene, the
/// look, the layout for a banner with a thumbnail in its middle, and the
/// lettering rule, in that order.
@Suite struct CoverPromptTests {
    private func scene(_ style: CoverStyle, word: String? = nil, words: [String?] = [nil, nil]) -> CoverScene {
        CoverScene(
            sensitive: false, style: style, subject: "the lamp",
            topics: [CoverTopic(topic: "the lamp", icon: "a brass lamp", word: words[0]),
                     CoverTopic(topic: "rust", icon: "a wire brush", word: words[1])],
            hero: "a lighthouse", scene: "A lighthouse wears a lampshade", look: "lithograph, orange.", word: word)
    }

    @Test func everyLookHasItsParts() {
        for style in CoverStyle.allCases {
            let parts = CoverPrompt.imagePrompt(for: scene(style)).components(separatedBy: "\n\n")
            #expect(parts.count == 4)
            #expect(parts[0] == "A wide 16:9 picture that fills the whole frame. A lighthouse wears a lampshade.")
            #expect(parts[1] == "Look: lithograph, orange.")
            #expect(parts[2].hasPrefix("Composition: "))
            #expect(parts[2].contains("shrunk to the size of a fingernail"), "\(style)")
            #expect(parts[2].contains("No blood, no wounds."), "\(style)")
            #expect(parts[3].hasSuffix("No realistic faces of real people."), "\(style)")
        }
    }

    @Test func theLayoutFollowsTheLook() {
        #expect(CoverPrompt.composition(for: .oneSet).hasPrefix("the centre piece is a square as tall as the picture"))
        #expect(CoverPrompt.composition(for: .oneSetWords) == CoverPrompt.composition(for: .oneSet))
        #expect(CoverPrompt.composition(for: .oneStory).hasPrefix("the first thing described is the hero"))
        for style in [CoverStyle.freeHand, .filmPoster, .brandWorld] {
            #expect(CoverPrompt.composition(for: style).hasPrefix("one dominant subject, huge, in the dead centre"))
        }
    }

    @Test func onlyTwoLooksLetterWords() {
        for style in [CoverStyle.freeHand, .oneSet, .oneStory] {
            #expect(CoverPrompt.lettering(for: scene(style, word: "LAMP", words: ["LAMP", "RUST"])) == CoverPrompt.noText)
        }
        #expect(CoverPrompt.noText.hasPrefix("No text, letters, numbers or signature anywhere."))
        #expect(CoverPrompt.lettering(for: scene(.brandWorld)).hasPrefix("The only lettering allowed is what is part of a real logo"))
        #expect(CoverPrompt.lettering(for: scene(.filmPoster, word: "LAMP")).hasPrefix("Lettering: exactly one word, LAMP, spelled L-A-M-P, in huge"))
        let words = CoverPrompt.lettering(for: scene(.oneSetWords, words: ["LAMP", "RUST"]))
        #expect(words.hasPrefix("Lettering: exactly 2 words, one for each thing,"))
        #expect(words.contains(": LAMP (L-A-M-P) on a brass lamp; RUST (R-U-S-T) on a wire brush. Spell them exactly like this."))
    }

    @Test func withoutAWordNothingIsLettered() {
        #expect(CoverPrompt.lettering(for: scene(.filmPoster)) == CoverPrompt.noText)
        #expect(CoverPrompt.lettering(for: scene(.oneSetWords)) == CoverPrompt.noText)
    }
}
