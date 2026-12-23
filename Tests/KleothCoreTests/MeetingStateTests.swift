import Foundation
import Testing
@testable import KleothCore

/// One state per meeting (redesign §5.2), from what is on disk and what runs.
@Suite struct MeetingStateTests {
    let at = Date(timeIntervalSince1970: 1_767_607_200)
    func failure(_ step: MeetingFailureStep, engine: MeetingEngine? = nil, dismissed: Bool = false) -> MeetingStatus {
        MeetingStatus(failure: MeetingFailure(step: step, message: "No credit left", engine: engine, at: at, dismissedAt: dismissed ? at : nil))
    }

    @Test func theStateTable() {
        let cases: [(MeetingFacts, MeetingState, String?)] = [
            (.init(isRecording: true, hasTranscript: false, hasSummary: false), .recording, "Recording"),
            (.init(work: .saving, hasTranscript: false, hasSummary: false), .saving, "Saving…"),
            (.init(work: .waiting, hasTranscript: true, hasSummary: true), .waiting, "Waiting"),
            (.init(work: .transcribing, hasTranscript: false, hasSummary: false), .transcribing, "Transcribing…"),
            (.init(work: .summarizing, hasTranscript: true, hasSummary: false), .summarizing, "Writing the summary…"),
            (.init(hasTranscript: false, hasSummary: false), .notTranscribed, "Not transcribed"),
            (.init(hasTranscript: true, hasSummary: false), .noSummary, "No summary"),
            (.init(hasTranscript: true, hasSummary: true), .ready, nil),
            (.init(hasTranscript: true, hasSummary: false, status: failure(.summary)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.transcription)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.audio)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.summary)), .notTranscribed, "Not transcribed"),
            (.init(hasTranscript: true, hasSummary: false, status: failure(.transcription)), .noSummary, "No summary"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.transcription, dismissed: true)), .notTranscribed, "Not transcribed"),
        ]
        for (facts, state, words) in cases {
            let condition = MeetingCondition(facts)
            #expect(condition.state == state)
            #expect(condition.state.words == words)
        }
        #expect(MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: failure(.summary, dismissed: true))).notes.isEmpty)
        let hidden = MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: failure(.summary), hidesFailure: true))
        #expect(hidden.state == .noSummary && hidden.notes.isEmpty)
    }

    @Test func aFailedCloudRunOfAReadyMeetingIsANote() {
        let condition = MeetingCondition(.init(hasTranscript: true, hasSummary: true, status: failure(.transcription, engine: .cloud)))
        #expect(condition.state == .ready)
        #expect(condition.notes == [MeetingNote(kind: .failure, title: "Transcription failed", detail: "No credit left", retry: .transcribeInCloud)])
        #expect(condition.rowText == "Transcription failed")
    }

    @Test func tryAgainRepeatsTheStepThatFailed() {
        func retry(_ status: MeetingStatus, transcript: Bool) -> MeetingRetry? {
            MeetingCondition(.init(hasTranscript: transcript, hasSummary: false, status: status)).notes.first?.retry
        }
        #expect(retry(failure(.summary), transcript: true) == .summarize)
        #expect(retry(failure(.summary), transcript: false) == nil)
        #expect(retry(failure(.transcription, engine: .onDevice), transcript: false) == .transcribeOnDevice)
        #expect(retry(failure(.transcription, engine: .cloud), transcript: false) == .transcribeInCloud)
        #expect(retry(failure(.transcription), transcript: false) == nil)
        #expect(retry(failure(.audio), transcript: false) == nil)
    }

    @Test func aMissingMicrophoneShowsWhileWorkingAndWhenReady() {
        let status = MeetingStatus(microphoneMissing: true)
        for work in [MeetingWork.waiting, .transcribing, .summarizing, nil] {
            let condition = MeetingCondition(.init(work: work, hasTranscript: true, hasSummary: true, status: status))
            #expect(condition.notes.map(\.title) == ["Your microphone was not recorded"])
        }
        #expect(MeetingCondition(.init(hasTranscript: true, hasSummary: true, status: status, hidesLaneNotes: true)).notes.isEmpty)
    }

    @Test func workingHidesTheLastFailureAndMessage() {
        let condition = MeetingCondition(.init(work: .waiting, hasTranscript: true, hasSummary: false,
                                               status: failure(.summary), message: "Try again in a minute."))
        #expect(condition.notes.isEmpty)
    }

    @Test func notesComeInOneOrder() {
        var status = failure(.summary)
        status.microphoneMissing = true
        let condition = MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: status,
                                               message: "Try again in a minute.", damagedLanes: "The other side's audio could not be read."))
        #expect(condition.notes.map(\.kind) == [.message, .failure, .missingMicrophone, .damagedLane])
        #expect(condition.spoken == "No credit left. Try again in a minute. Summary failed. Your microphone was not recorded. The other side's audio could not be read")
    }
}
