import Testing
@testable import KleothCore

/// Which cards stand under the facts and which above the transcript.
@Suite struct MeetingPageCardsTests {
    private func condition(
        _ work: MeetingWork? = nil, transcript: Bool = true, summary: Bool = true, status: MeetingStatus = .init(), message: String? = nil
    ) -> MeetingCondition {
        MeetingCondition(MeetingFacts(work: work, hasTranscript: transcript, hasSummary: summary, status: status, message: message))
    }

    private func cards(_ condition: MeetingCondition, _ transcript: MeetingPageCommands.Part = .readable, hasSound: Bool = true) -> [String] {
        MeetingPageCards.underFacts(condition, transcript: transcript, hasSound: hasSound).map(name)
    }

    private func name(_ card: MeetingPageCards.Card) -> String {
        switch card {
        case .note(let note): note.kind.rawValue
        case .notTranscribed(let hasHeading, let hasSound): "not transcribed\(hasHeading ? "" : ", no heading")\(hasSound ? "" : ", no sound")"
        case .noSummary: "no summary"
        }
    }

    @Test func aFinishedMeetingHasNone() {
        #expect(cards(condition()) == [])
        #expect(MeetingPageCards.aboveTranscript(condition(), transcript: .readable) == [])
    }

    @Test func withoutATranscript() {
        #expect(cards(condition(transcript: false, summary: false), .missing) == ["not transcribed"])
        #expect(cards(condition(transcript: false, summary: false), .missing, hasSound: false) == ["not transcribed, no sound"])
        // While something runs its line is enough.
        for work in [MeetingWork.saving, .waiting, .transcribing] {
            #expect(cards(condition(work, transcript: false, summary: false), .missing) == [])
        }
        let recording = MeetingCondition(MeetingFacts(isRecording: true, hasTranscript: false, hasSummary: false))
        #expect(cards(recording, .missing) == [])
        let failed = MeetingStatus(failure: MeetingFailure(step: .transcription, message: "No internet.", engine: .onDevice, at: .now))
        #expect(cards(condition(transcript: false, summary: false, status: failed), .missing) == ["failure", "not transcribed, no heading"])
    }

    @Test func withoutASummary() {
        #expect(cards(condition(summary: false)) == ["no summary"])
        #expect(cards(condition(summary: false), .unread) == ["no summary"])
        #expect(cards(condition(.summarizing, summary: false)) == [])
        // Nothing to write one from.
        #expect(cards(condition(summary: false), .empty) == [])
        #expect(cards(condition(summary: false), .unreadable) == [])
        let failed = MeetingStatus(failure: MeetingFailure(step: .summary, message: "No credit.", engine: nil, at: .now))
        #expect(cards(condition(summary: false, status: failed)) == ["failure"])
        #expect(cards(condition(summary: false, message: "Try again in a minute.")) == ["message", "no summary"])
    }

    @Test func whatIsWrongWithTheSoundStandsAboveTheTranscript() {
        var status = MeetingStatus(outdatedSummary: true)
        status.microphoneMissing = true
        let ready = condition(status: status)
        #expect(cards(ready) == ["outdatedSummary"])
        #expect(MeetingPageCards.aboveTranscript(ready, transcript: .readable).map(name) == ["missingMicrophone"])
        // Without a transcript there is no "above".
        let bare = condition(transcript: false, summary: false, status: status)
        #expect(cards(bare, .missing) == ["missingMicrophone", "not transcribed"])
        #expect(MeetingPageCards.aboveTranscript(bare, transcript: .missing) == [])
    }
}
