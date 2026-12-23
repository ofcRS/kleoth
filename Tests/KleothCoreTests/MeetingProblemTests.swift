import Foundation
import Testing
@testable import KleothCore

/// Where each thing that goes wrong is said (redesign §5.2).
@Suite struct MeetingProblemTests {
    @Test func whereEachProblemIsSaid() {
        let reason = "No credit\nleft"
        let cases: [(MeetingProblem, MeetingProblem.Outcome)] = [
            (.summaryFailed(reason), .keep(.summary, "No credit left", nil)),
            (.noSummaryAI(.noProvider, picked: false, asked: false), .nothing),
            (.noSummaryAI(.noProvider, picked: false, asked: true), .statusLine("No AI is set up.")),
            (.noSummaryAI(.timedOut, picked: false, asked: false), .nothing),
            (.noSummaryAI(.timedOut, picked: false, asked: true), .keep(.summary, ProviderError.timedOut.localizedDescription, nil)),
            (.noSummaryAI(.timedOut, picked: true, asked: false), .keep(.summary, ProviderError.timedOut.localizedDescription, nil)),
            (.transcriptionFailed(reason, .onDevice, restored: false), .keep(.transcription, "No credit left", .onDevice)),
            (.transcriptionFailed(reason, .cloud, restored: true), .keep(.transcription, "The earlier transcript is back. No credit left", .cloud)),
            (.transcriptNotPutAway(reason, .cloud), .keep(.transcription, "Not started: the saved transcript can't be moved. No credit left", .cloud)),
            (.stopFailed(reason), .keep(.audio, "No credit left", nil)),
            (.soundFinishedAfterTranscript, .keep(.audio, "Part of the sound was finished after the transcript. Transcribe it again to include it.", nil)),
            (.passing("Try again in a minute."), .thisLaunch("Try again in a minute.")),
        ]
        for (problem, outcome) in cases { #expect(problem.outcome() == outcome) }
        #expect(MeetingProblem.noSummaryAI(.timedOut, picked: true, asked: true).outcome(busy: true)
            == .statusLine("Summary failed: \(ProviderError.timedOut.localizedDescription)"))
        #expect(MeetingProblem.passing("Try again in a minute.").outcome(busy: true) == .statusLine("Try again in a minute."))
    }

    @Test func whatFinishingTheSoundMeans() {
        #expect(SoundFinish(finishedLane: true, lanesLeft: true, hasTranscript: true) == .stillUnfinished)
        #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: true) == .transcriptLacksIt)
        #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
        #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
        #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: true) == .nothing)
    }
}
