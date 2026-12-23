import Testing
@testable import KleothCore

/// How the app names a speaker, and which colour they get.
@Suite struct SpeakerDisplayTests {
    @Test func aSpeakerWithoutANameHasANumber() {
        #expect(SpeakerDisplay.name(id: "speaker_2", name: nil) == "Speaker 3")
        #expect(SpeakerDisplay.name(id: "speaker_2", name: "  ") == "Speaker 3")
        #expect(SpeakerDisplay.name(id: "speaker_2", name: "speaker_2") == "Speaker 3")
        #expect(SpeakerDisplay.name(id: "speaker_0", name: "Wren") == "Wren")
        #expect(SpeakerDisplay.name(id: "guest", name: nil) == "guest")
    }

    @Test func aHighlightTakesItsSpeakersId() {
        let transcript = Transcript(utterances: [Utterance(speakerId: "speaker_0", speakerName: "Wren", text: "Hello"),
                                                 Utterance(speakerId: "speaker_2", text: "Hi")], languageCode: "en", durationSecs: 2)
        #expect(SpeakerDisplay.id(named: " wren ", in: transcript) == "speaker_0")
        #expect(SpeakerDisplay.id(named: "speaker_2", in: transcript) == "speaker_2")
        #expect(SpeakerDisplay.id(named: "Ines", in: transcript) == nil)
    }

    @Test func slotsNeverDependOnTheLaunch() {
        #expect(SpeakerDisplay.slot(id: "speaker_0", name: "Wren") == .you)
        #expect(SpeakerDisplay.slot(id: "speaker_1", name: nil) == .them)
        #expect(SpeakerDisplay.slot(id: "x", name: "You") == .you)
        #expect(SpeakerDisplay.slot(id: "speaker_2", name: nil) == .other(2))
        #expect(SpeakerDisplay.slot(id: "Ines", name: "Ines") == .other(0xc16))   // pinned: FNV-1a of "ines"
    }

    /// Ids come from files and models: none may crash or give a negative slot.
    @Test func oddNumbersAreSafe() {
        #expect(SpeakerDisplay.slot(id: "speaker_-2", name: nil) == .other(2))
        #expect(SpeakerDisplay.name(id: "speaker_-2", name: nil) == "speaker_-2")
        let huge = "speaker_99999999999999999999"
        #expect(SpeakerDisplay.name(id: huge, name: nil) == huge)
        #expect(SpeakerDisplay.name(id: "speaker_\(Int.max)", name: nil) == "speaker_\(Int.max)")
        guard case .other(let slot) = SpeakerDisplay.slot(id: huge, name: nil) else { Issue.record("not other"); return }
        #expect((0...0xFFF).contains(slot))
    }
}
