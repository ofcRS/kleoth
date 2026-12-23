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

    /// One Try Again: the failure's when there is one.
    @Test func anOutdatedSummaryIsSaid() {
        func condition(_ status: MeetingStatus, work: MeetingWork? = nil, summary: Bool = true, hides: Bool = false) -> MeetingCondition {
            MeetingCondition(.init(work: work, hasTranscript: true, hasSummary: summary, status: status, hidesOutdatedSummary: hides))
        }
        var status = MeetingStatus(outdatedSummary: true)
        let note = MeetingNote(kind: .outdatedSummary, title: "Summary out of date", detail: "It is from the earlier transcript.", retry: .summarize)
        #expect(condition(status).notes == [note])
        // Nothing failed there.
        #expect(note.button == "New Summary")
        #expect(condition(status).state == .ready && condition(status).rowText == "Summary out of date")
        #expect(condition(status, work: .summarizing).notes.isEmpty)
        #expect(condition(status, summary: false).notes.isEmpty)
        #expect(condition(status, hides: true).notes.isEmpty)
        status.failure = failure(.summary).failure
        #expect(condition(status).notes.map(\.retry) == [.summarize, nil])
        #expect(condition(status).notes[0].button == "Try Again")
        status.failure = failure(.summary, dismissed: true).failure
        #expect(condition(status).notes == [note])
        status.failure = failure(.transcription, engine: .cloud).failure
        #expect(condition(status).notes.map(\.retry) == [.transcribeInCloud, .summarize])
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

    // MARK: - What Try Again sends

    @Test func tryAgainNamesWhoGetsWhat() throws {
        let here = ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://127.0.0.2:1/v1", "http://[::1]:1234/v1"]
        let there = ["http://192.168.0.7:11434/v1", "https://ai.lighthouse.example/v1", "http://127.lighthouse.example/v1"]
        func sends(_ retry: MeetingRetry, _ ai: AIInUse, _ server: String = "http://localhost:11434/v1") throws -> String? {
            retry.sends(summaryAI: ai, localServer: try #require(URL(string: server)))
        }
        #expect(try sends(.summarize, .named(.codex)) == "The transcript, title and people's names go to Codex.")
        #expect(try sends(.summarize, .unnamed) == "The transcript, title and people's names go to your AI.")
        #expect(try sends(.summarize, .notSetUp) == nil)
        #expect(try sends(.summarize, .named(.appleOnDevice)) == nil)
        for server in here { #expect(try sends(.summarize, .named(.localServer), server) == nil, "\(server)") }
        for server in there {
            #expect(try sends(.summarize, .named(.localServer), server) == "The transcript, title and people's names go to your local server.", "\(server)")
        }
        // A new transcript is summarized too.
        #expect(try sends(.transcribeOnDevice, .notSetUp) == nil)
        #expect(try sends(.transcribeOnDevice, .named(.claudeCode)) == "The transcript, title and people's names go to Claude Code.")
        #expect(try sends(.transcribeInCloud, .notSetUp) == "Sends the sound to ElevenLabs again.")
        #expect(try sends(.transcribeInCloud, .named(.localServer)) == "Sends the sound to ElevenLabs again.")
        #expect(try sends(.transcribeInCloud, .named(.openRouter)) == "Sends the sound to ElevenLabs again. The transcript, title and people's names go to OpenRouter.")
        let home = try #require(URL(string: here[0]))
        #expect(MeetingRetry.summarize.sends(summaryAI: .named(.codex), localServer: home, personalContext: true)
            == "The transcript, title, people's names and personal context go to Codex.")
        #expect(MeetingRetry.summarize.sends(summaryAI: .named(.localServer), localServer: home, personalContext: true) == nil)
    }

    /// The click carries what the page said; another receiver by then gets nothing.
    @Test func onlyTheReceiverThatWasNamedGetsTheTranscript() throws {
        let here = try #require(URL(string: "http://localhost:11434/v1")), there = try #require(URL(string: "http://192.168.0.7:11434/v1"))
        func goes(_ shown: AIInUse, _ found: AIProvider, shownServer: URL? = nil, server: URL? = nil) -> Bool {
            SummaryReceiver(shown, localServer: shownServer ?? here).isStill(found, localServer: server ?? here)
        }
        #expect(goes(.named(.codex), .codex))
        #expect(goes(.named(.localServer), .localServer))
        // The local server quit: Automatic comes to a cloud one. And back again.
        #expect(!goes(.named(.localServer), .claudeCode))
        #expect(!goes(.named(.claudeCode), .localServer))
        #expect(!goes(.named(.claudeCode), .openRouter))
        // The page named nobody.
        #expect(!goes(.unnamed, .openRouter) && !goes(.notSetUp, .openRouter))
        // The server moved off this Mac.
        #expect(!goes(.named(.localServer), .localServer, server: there))
        // Nothing was to leave this Mac, and nothing does.
        #expect(goes(.notSetUp, .localServer))

        // Kept with the meeting. True as well when the page still said "your AI" and nothing changed.
        let problem = MeetingProblem.receiverChanged(.localServer), text = "The transcript would go to your local server. Try Again sends it."
        #expect(problem.outcome() == .notSent(text))
        #expect(problem.outcome(busy: true) == .statusLine("Summary not sent: " + text))
    }

    /// Nothing went wrong, so nothing calls it failed.
    @Test func aSummaryThatWasNotSentHasNotFailed() {
        let status = MeetingStatus(failure: MeetingFailure(step: .summary, message: "Why.", at: Date(), notSent: true))
        let without = MeetingCondition(MeetingFacts(hasTranscript: true, hasSummary: false, status: status))
        #expect(without.state == .notSent && !without.state.isWorking)
        #expect(without.rowText == "Summary not sent" && without.spoken == "Summary not sent")
        #expect(without.notes == [MeetingNote(kind: .notSent, title: "Summary not sent", detail: "Why.", retry: .summarize)])
        // Over the summary there was, which is out of date.
        var old = status
        old.outdatedSummary = true
        let with = MeetingCondition(MeetingFacts(hasTranscript: true, hasSummary: true, status: old))
        #expect(with.state == .ready && with.rowText == "Summary not sent")
        #expect(with.notes.map(\.kind) == [.notSent, .outdatedSummary])
        #expect(with.spoken == "Summary not sent. Summary out of date")
        // Dismissed.
        #expect(MeetingCondition(MeetingFacts(hasTranscript: true, hasSummary: false, status: status, hidesFailure: true)).state == .noSummary)
    }

    /// Said in place of the receiver, on a Try Again that is off.
    @Test func aRetryThatCanOnlyFailSaysWhy() {
        typealias Found = Result<ProviderFactory.Selection, ProviderError>
        func obstacle(_ retry: MeetingRetry, _ summary: Found?, pick: AIProvider? = nil, key: Bool = true) -> String? {
            retry.obstacle(summary: summary, pick: pick, hasCloudKey: key)
        }
        let works = Found.success(.init(provider: .codex, model: "", fellThroughFrom: nil))
        #expect(obstacle(.summarize, works) == nil)
        #expect(obstacle(.summarize, nil, pick: .codex) == nil)     // still looking
        #expect(obstacle(.summarize, works, key: false) == nil)
        for (error, pick, text) in [
            (ProviderError.noProvider, .openRouter, "OpenRouter has no API key. Add it in Settings → AI and Keys."),
            (.noProvider, nil, "No AI is set up."),
            (.notSignedIn(tool: "Codex"), .codex, "Codex is not signed in. Open a terminal, run `codex login`, and sign in."),
            (.from(provider: .claudeCode, reason: "Did not answer", url: URL(fileURLWithPath: "/")), .claudeCode, "Claude Code did not answer."),
        ] as [(ProviderError, AIProvider?, String)] {
            #expect(obstacle(.summarize, .failure(error), pick: pick) == text)
            // The transcript is worth having without a summary.
            #expect(obstacle(.transcribeOnDevice, .failure(error), pick: pick, key: false) == nil)
            #expect(obstacle(.transcribeInCloud, .failure(error), pick: pick) == nil)
        }
        #expect(obstacle(.transcribeInCloud, works, key: false) == SettingsText.cloudKeyMissing)
    }

    /// Everything the list, the page and the popover say about it (the
    /// title, the row, VoiceOver, the card): a note, not a failure.
    @Test func aMeetingThatOnlyLacksItsMicrophoneNeverSaysFailed() throws {
        let condition = MeetingCondition(MeetingFacts(hasTranscript: true, hasSummary: true, status: MeetingStatus(microphoneMissing: true)))
        #expect(condition.state == .ready)
        let note = try #require(condition.notes.first)
        #expect(condition.notes.count == 1 && note.kind == .missingMicrophone && note.retry == nil)
        for text in [condition.rowText, condition.spoken, note.title, note.detail].compactMap({ $0 }) {
            #expect(!text.localizedCaseInsensitiveContains("fail"), "\(text)")
        }
    }
}
