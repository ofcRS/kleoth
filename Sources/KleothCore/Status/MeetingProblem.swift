import Foundation

/// What went wrong, and where it is said (redesign §5.2).
public enum MeetingProblem: Sendable, Equatable {
    case summaryFailed(String)
    /// `picked`: the user chose this AI (not Automatic). `asked`: the user clicked Summarize.
    case noSummaryAI(ProviderError, picked: Bool, asked: Bool)
    /// The AI found at the click is not the one the page named (`SummaryReceiver`).
    case receiverChanged(AIProvider)
    case transcriptionFailed(String, MeetingEngine)
    case transcriptNotPutAway(String, MeetingEngine)
    case stopFailed(String)
    case soundFinishedAfterTranscript
    /// True only now, or found again each time.
    case passing(String)

    public enum Outcome: Sendable, Equatable {
        /// `status.json`.
        case keep(MeetingFailureStep, String, MeetingEngine?)
        /// `status.json` too, but not as a failure: the summary was held back.
        case notSent(String)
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
        case .notSent(let message): return .statusLine("\(MeetingFailure.notSentTitle): \(message)")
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
            return asked ? .statusLine(SettingsText.noAISetUp) : .nothing
        case .noSummaryAI(let error, let picked, let asked):
            return picked || asked ? .keep(.summary, AfterMeetingText.line(Self.reason(for: error)), nil) : .nothing
        case .receiverChanged(let found):
            return .notSent(SettingsText.receiverChanged(.named(found)))
        case .transcriptionFailed(let reason, let engine):
            return .keep(.transcription, AfterMeetingText.line(reason), engine)
        case .transcriptNotPutAway(let reason, let engine):
            return .keep(.transcription, AfterMeetingText.line("Not started: a new transcript can't be saved. " + reason), engine)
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
    /// A transcription run that threw: it never started, or it failed.
    public static func transcription(_ error: any Error, _ engine: MeetingEngine) -> MeetingProblem {
        switch error {
        case MeetingStoreError.transcriptNotPutAway, MeetingStoreError.transcriptFileUnreadable, MeetingStoreError.locked:
            return .transcriptNotPutAway(error.localizedDescription, engine)
        default: break
        }
        return .transcriptionFailed(reason(for: error, engine: engine), engine)
    }

    /// `error` as one sentence for a meeting or the popover. `engine: .cloud`
    /// for a cloud transcription, where a network error is ElevenLabs' own.
    /// An error without words of its own gives its name or number, never
    /// "The operation couldn't be completed. (KleothCore.ScribeError error 0.)",
    /// and never a server's raw answer or the model's own text: they can quote the meeting.
    public static func reason(for error: any Error, engine: MeetingEngine? = nil) -> String {
        if error is ScribeError || (engine == .cloud && (error is URLError || error is KleothTimeoutError || error is DecodingError)) {
            return DictationTranscription.summary(of: error, attempts: 1).detail
        }
        if error is CancellationError { return "Stopped before it finished." }
        switch error {
        case OpenRouterError.httpError(let status, let body):
            // The local server's client throws this too: no provider is named.
            let message = serverMessage(in: body).map { " " + $0 + (".!?…".contains($0.last ?? ".") ? "" : ".") }
            return "The AI answered HTTP \(status).\(message ?? "")"
        case SummarizerError.invalidJSON(let snippet) where !snippet.isEmpty:
            return "The model did not return a complete summary."
        case ProviderError.backend(let message):
            return withoutJSON(message)
        default: break
        }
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

    /// `error.message` of a JSON answer.
    private static func serverMessage(in body: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        let message = (object?["error"] as? [String: Any])?["message"] as? String
        return message.map { AfterMeetingText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A command line tool's message, with only `error.message` of a JSON answer in it.
    private static func withoutJSON(_ text: String) -> String {
        guard let json = text.range(of: #"\{\s*""#, options: .regularExpression) else { return text }
        let parts = [text[..<json.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines),
                     serverMessage(in: String(text[json.lowerBound...])) ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? "The AI answered with an error." : parts.joined(separator: " ")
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
