import Foundation

/// What went wrong, and where it is said (redesign §5.2).
public enum MeetingProblem: Sendable, Equatable {
    case summaryFailed(String)
    /// `picked`: the user chose this AI (not Automatic). `asked`: the user clicked Summarize.
    case noSummaryAI(ProviderError, picked: Bool, asked: Bool)
    /// `restored`: the old transcript is back.
    case transcriptionFailed(String, MeetingEngine, restored: Bool)
    case transcriptNotPutAway(String, MeetingEngine)
    case stopFailed(String)
    case soundFinishedAfterTranscript
    /// True only now, or found again each time.
    case passing(String)

    public enum Outcome: Sendable, Equatable {
        /// `status.json`.
        case keep(MeetingFailureStep, String, MeetingEngine?)
        /// On the meeting, in memory.
        case thisLaunch(String)
        case statusLine(String)
        case nothing
    }

    /// `busy`: another run owns the folder now, so nothing is put on the meeting.
    public func outcome(busy: Bool = false) -> Outcome {
        let outcome = idleOutcome
        guard busy else { return outcome }
        switch outcome {
        case .keep(let step, let message, _): return .statusLine("\(step.title): \(message)")
        case .thisLaunch(let message): return .statusLine(message)
        case .statusLine, .nothing: return outcome
        }
    }

    private var idleOutcome: Outcome {
        // One line each: `status.json` keeps only the last line of a message.
        switch self {
        case .summaryFailed(let reason):
            return .keep(.summary, AfterMeetingText.line(reason), nil)
        case .noSummaryAI(.noProvider, _, let asked):
            return asked ? .statusLine("No AI is set up.") : .nothing
        case .noSummaryAI(let error, let picked, let asked):
            return picked || asked ? .keep(.summary, AfterMeetingText.line(error.localizedDescription), nil) : .nothing
        case .transcriptionFailed(let reason, let engine, let restored):
            return .keep(.transcription, AfterMeetingText.line((restored ? "The earlier transcript is back. " : "") + reason), engine)
        case .transcriptNotPutAway(let reason, let engine):
            return .keep(.transcription, AfterMeetingText.line("Not started: the saved transcript can't be moved. " + reason), engine)
        case .stopFailed(let reason):
            return .keep(.audio, AfterMeetingText.line(reason), nil)
        case .soundFinishedAfterTranscript:
            return .keep(.audio, "Part of the sound was finished after the transcript. Transcribe it again to include it.", nil)
        case .passing(let message):
            return .thisLaunch(message)
        }
    }
}

extension MeetingProblem {
    /// `error` as one sentence for a meeting or the popover. `engine: .cloud`
    /// for a cloud transcription, where a network error is ElevenLabs' own.
    /// An error without words of its own gives its name or number, never
    /// "The operation couldn't be completed. (KleothCore.ScribeError error 0.)".
    public static func reason(for error: any Error, engine: MeetingEngine? = nil) -> String {
        if error is ScribeError || (engine == .cloud && (error is URLError || error is KleothTimeoutError || error is DecodingError)) {
            return DictationTranscription.summary(of: error, attempts: 1).detail
        }
        if error is CancellationError { return "Stopped before it finished." }
        let text = error.localizedDescription
        let bridged = error as NSError
        // The system's stand-in names the domain; real words never do.
        guard text.contains(bridged.domain) else { return text }
        guard bridged.domain == String(reflecting: type(of: error)) else {
            return "macOS error \(bridged.code) (\(bridged.domain))."
        }
        let words = String(describing: error)
        guard words.contains(" ") else { return "Unexpected error (\(words))." }
        return words.hasSuffix(".") ? words : words + "."
    }
}

/// What a pass over a folder whose stop never finished means for its status.
public enum SoundFinish: Sendable, Equatable {
    case stillUnfinished, transcriptLacksIt, clearAudioFailure, nothing

    public init(finishedLane: Bool, lanesLeft: Bool, hasTranscript: Bool) {
        if lanesLeft {
            self = .stillUnfinished
        } else if !hasTranscript {
            self = .clearAudioFailure
        } else {
            self = finishedLane ? .transcriptLacksIt : .nothing
        }
    }
}
