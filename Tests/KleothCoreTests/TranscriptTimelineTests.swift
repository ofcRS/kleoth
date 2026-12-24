import Foundation
import Testing
@testable import KleothCore

@Suite struct TranscriptTimelineTests {
    private func timeline(_ starts: [Double?]) -> TranscriptTimeline {
        TranscriptTimeline(Transcript(utterances: starts.map { Utterance(speakerId: "speaker_0", start: $0, text: "Aye.") }))
    }

    @Test func turnAt() {
        let turns = timeline([0, 10, 10, 30])
        for (seconds, turn) in [(0.0, 0), (9.9, 0), (10, 2), (29.9, 2), (30, 3), (500, 3)] {
            #expect(turns.turn(at: seconds) == turn, "\(seconds)")
        }
    }

    @Test func aTurnWithoutAStartIsSkipped() {
        let turns = timeline([0, nil, 10, nil])
        #expect(turns.turn(at: 5) == 0 && turns.turn(at: 50) == 2)
        #expect(timeline([nil, nil]).turn(at: 5) == nil)
    }

    @Test func startsThatGoBack() {
        let turns = timeline([0, 20, 15])
        #expect(turns.turn(at: 14) == 0 && turns.turn(at: 16) == 2 && turns.turn(at: 21) == 2)
    }

    @Test func nothingIsPlaying() {
        #expect(timeline([]).turn(at: 0) == nil)
        #expect(timeline([4, 10]).turn(at: 3.9) == nil)
        for seconds in [Double.nan, .infinity, -.infinity] { #expect(timeline([0, 10]).turn(at: seconds) == nil) }
        #expect(timeline([.nan, 10]).turn(at: 11) == 1)
    }

    /// Two that say the same are the same: a page that reloads changes nothing.
    @Test func equalTranscriptsAreEqual() {
        let one = Transcript(utterances: [Utterance(speakerId: "speaker_0", speakerName: "Wren", start: 1, end: 2, text: "Aye.")], languageCode: "en")
        var other = one
        #expect(one == other)
        other.utterances[0].speakerName = "Ines"
        #expect(one != other)
    }
}
