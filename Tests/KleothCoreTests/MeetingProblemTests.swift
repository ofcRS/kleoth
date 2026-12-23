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
            (.transcriptionFailed(reason, .onDevice), .keep(.transcription, "No credit left", .onDevice)),
            (.transcriptionFailed(reason, .cloud), .keep(.transcription, "No credit left", .cloud)),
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

    @Test func aRunThatNeverStartedSaysSo() {
        #expect(MeetingProblem.transcription(MeetingStoreError.transcriptNotPutAway(folder: "variants"), .cloud).outcome()
            == .keep(.transcription, "Not started: the saved transcript can't be moved. \"variants\" is not a folder Kleoth can write to.", .cloud))
        #expect(MeetingProblem.transcription(CancellationError(), .onDevice).outcome()
            == .keep(.transcription, "Stopped before it finished.", .onDevice))
    }

    @Test func whatFinishingTheSoundMeans() {
        #expect(SoundFinish(finishedLane: true, lanesLeft: true, hasTranscript: true) == .stillUnfinished)
        #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: true) == .transcriptLacksIt)
        #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
        #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
        #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: true) == .nothing)
    }

    /// Every reason says what happened: never "The operation couldn't be completed. (Module.Type error 0.)".
    @Test func anErrorReadsAsASentence() {
        enum Plain: Error { case noFormat }
        struct Described: Error, CustomStringConvertible { var description: String { "The file is locked" } }
        let noCredit = #"{"detail":{"status":"quota_exceeded","message":"You have 0 credits remaining."}}"#
        let badKey = #"{"detail":{"status":"invalid_api_key","message":"Invalid API key"}}"#
        let cloud: [(any Error, String)] = [
            (ScribeError.httpError(status: 401, body: noCredit), "Scribe answered HTTP 401. You have 0 credits remaining."),
            (ScribeError.httpError(status: 401, body: badKey), "Scribe answered HTTP 401. Invalid API key."),
            (ScribeError.httpError(status: 401, body: ""), "Scribe answered HTTP 401 — check the ElevenLabs key in Settings."),
            (ScribeError.httpError(status: 402, body: noCredit), "Scribe answered HTTP 402. You have 0 credits remaining."),
            (ScribeError.httpError(status: 429, body: ""), "Scribe answered HTTP 429 (too many requests)."),
            (ScribeError.httpError(status: 503, body: "<html>"), "Scribe answered HTTP 503."),
            (ScribeError.invalidResponse, "Scribe's answer was not an HTTP response."),
            (URLError(.notConnectedToInternet), "The Mac was offline."),
            (URLError(.timedOut), "The connection to Scribe timed out."),
            (KleothTimeoutError(seconds: 60), "Scribe didn't answer within 60 s."),
            (DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad")), "Scribe's answer couldn't be read."),
        ]
        for (error, text) in cloud { #expect(MeetingProblem.reason(for: error, engine: .cloud) == text) }

        let anywhere: [(any Error, String)] = [
            (ScribeError.httpError(status: 503, body: ""), "Scribe answered HTTP 503."),
            (ProviderError.timedOut, "The AI provider did not answer in time."),
            (CancellationError(), "Stopped before it finished."),
            (Described(), "The file is locked."),
            (Plain.noFormat, "Unexpected error (noFormat)."),
            (NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868), "macOS error -10868 (com.apple.coreaudio.avfaudio)."),
            (NSError(domain: "X", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk is full."]), "The disk is full."),
        ]
        for (error, text) in anywhere { #expect(MeetingProblem.reason(for: error) == text) }
        // The model's download on this Mac is not Scribe.
        #expect(!MeetingProblem.reason(for: URLError(.notConnectedToInternet), engine: .onDevice).contains("Scribe"))
        #expect(!MeetingProblem.reason(for: URLError(.notConnectedToInternet), engine: .onDevice).contains("NSURLErrorDomain error"))
    }

    /// Never a server's raw answer or the model's words: `status.json` holds nothing of the meeting.
    @Test func aReasonHoldsNoAnswer() {
        func openRouter(_ status: Int, _ body: String) -> any Error { OpenRouterError.httpError(status: status, bodySnippet: body) }
        let refused = #"{"error":{"code":403,"message":"Your input was flagged","metadata":{"reasons":["x"],"flagged_input":"Wren said the lens is late"}}}"#
        let cases: [(any Error, String)] = [
            (openRouter(403, refused), "The AI answered HTTP 403. Your input was flagged."),
            (openRouter(402, #"{"error":{"message":"Insufficient credits."}}"#), "The AI answered HTTP 402. Insufficient credits."),
            (openRouter(400, #"{"error":"the lens is late"}"#), "The AI answered HTTP 400."),
            (openRouter(403, String(refused.dropLast(12))), "The AI answered HTTP 403."),
            (openRouter(502, "<html>Wren</html>"), "The AI answered HTTP 502."),
            (openRouter(500, ""), "The AI answered HTTP 500."),
            (SummarizerError.invalidJSON(snippet: "The lens is late"), "The model did not return a complete summary."),
            (SummarizerError.invalidJSON(snippet: ""), "The model returned an empty answer."),
            (ProviderError.backend(#"API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
             "API Error: 529 Overloaded"),
            (ProviderError.backend(#"API Error: 400 {"type":"error","input":"Wren"#), "API Error: 400"),
            (ProviderError.backend(#"{"input":"Wren"}"#), "The AI answered with an error."),
            (ProviderError.backend("The usage limit is reached."), "The usage limit is reached."),
        ]
        for (error, text) in cases {
            #expect(MeetingProblem.reason(for: error) == text)
            if let error = error as? ProviderError {
                #expect(MeetingProblem.noSummaryAI(error, picked: true, asked: false).outcome() == .keep(.summary, text, nil))
            }
        }
        #expect(throws: ProviderError.backend("Claude Code returned unreadable output.")) {
            try ClaudeCodeClient.parse(Data("Wren said the lens is late".utf8))
        }
    }

    /// What reaches `status.json` keeps the hint about the key.
    @Test func theScrubberLeavesTheReasonsReadable() {
        for status in [401, 402, 429, 503] {
            let reason = MeetingProblem.reason(for: ScribeError.httpError(status: status, body: ""), engine: .cloud)
            #expect(AfterMeetingText.scrubbedLastLine(of: reason, limit: MeetingStatusStore.messageLimit) == reason)
        }
    }
}
