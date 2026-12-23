import Foundation

/// What Try Again does.
public enum MeetingRetry: Sendable, Equatable { case summarize, transcribeOnDevice, transcribeInCloud }

extension MeetingRetry {
    /// What leaves this Mac when it is clicked, and to whom; nil when nothing
    /// does. A new transcript is summarized too, so it goes to the AI as well.
    /// `summaryAI`: the AI that would write the summary now, which on
    /// Automatic can be another one than the one that failed.
    public func sends(summaryAI: AIInUse, localServer: URL) -> String? {
        let sound = self == .transcribeInCloud ? SettingsText.tryAgainCloud : nil
        var receiver = summaryAI.name
        switch summaryAI {
        case .named(.appleOnDevice): receiver = nil
        case .named(.localServer) where Self.isThisMac(localServer): receiver = nil
        default: break
        }
        let parts = [sound, receiver.map { "The transcript goes to \($0)." }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Why a click could only fail now; nil while the AI is still looked up.
    /// `summary`: what the lookup came to, `pick`: the AI the user chose.
    public func obstacle(summary: Result<ProviderFactory.Selection, ProviderError>?, pick: AIProvider?,
                         hasCloudKey: Bool) -> String? {
        switch self {
        case .transcribeOnDevice: return nil
        case .transcribeInCloud: return hasCloudKey ? nil : SettingsText.cloudKeyMissing
        case .summarize:
            guard case .failure(let error)? = summary else { return nil }
            guard error == .noProvider else { return error.localizedDescription }
            return pick == .openRouter ? SettingsText.openRouterKeyMissing : SettingsText.noAISetUp
        }
    }

    private static func isThisMac(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if ["localhost", "::1", "[::1]"].contains(host) { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }
}

/// Who a meeting's page said gets the transcript, taken along with the click.
/// The AI is looked up again when the summary starts, minutes later after a
/// transcription, and can be another one by then: it gets nothing.
public struct SummaryReceiver: Sendable, Equatable {
    /// Nil: nothing was to leave this Mac.
    private let line: String?

    public init(_ shown: AIInUse, localServer: URL) {
        line = MeetingRetry.summarize.sends(summaryAI: shown, localServer: localServer)
    }

    public func isStill(_ found: AIProvider, localServer: URL) -> Bool {
        self == SummaryReceiver(.named(found), localServer: localServer)
    }
}

/// What the app is doing with a meeting now.
public enum MeetingWork: Sendable, Equatable { case saving, waiting, transcribing, summarizing }

/// The one state of a meeting (redesign §5.2), the same in the list, the page,
/// the popover and VoiceOver.
public enum MeetingState: Sendable, Equatable {
    case recording, saving, waiting, transcribing, summarizing, failed(String), notSent, notTranscribed, noSummary, ready

    /// Nil for ready.
    public var words: String? {
        switch self {
        case .recording: return "Recording"
        case .saving: return "Saving…"
        case .waiting: return "Waiting"
        case .transcribing: return "Transcribing…"
        case .summarizing: return "Writing the summary…"
        case .failed(let reason): return reason
        case .notSent: return MeetingFailure.notSentTitle
        case .notTranscribed: return "Not transcribed"
        case .noSummary: return "No summary"
        case .ready: return nil
        }
    }

    public var isWorking: Bool {
        switch self {
        case .saving, .waiting, .transcribing, .summarizing: return true
        case .recording, .failed, .notSent, .notTranscribed, .noSummary, .ready: return false
        }
    }
}

/// Something to say about a meeting beside its state.
public struct MeetingNote: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case message, failure, notSent, outdatedSummary, missingMicrophone, damagedLane }
    public var kind: Kind
    /// For a row, and the card's first line.
    public var title: String
    /// The card's second line.
    public var detail: String?
    /// Nil = no Try Again.
    public var retry: MeetingRetry?

    public init(kind: Kind, title: String, detail: String? = nil, retry: MeetingRetry? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.retry = retry
    }

    public var id: String { "\(kind.rawValue) \(title)" }
}

/// What is known about a meeting, from its folder and the app's memory.
public struct MeetingFacts: Sendable {
    var isRecording: Bool
    var work: MeetingWork?
    var hasTranscript: Bool
    var hasSummary: Bool
    var status: MeetingStatus
    /// True only now, so kept in memory.
    var message: String?
    /// The sentence about a side that can't be read.
    var damagedLanes: String?
    /// Dismissed for this launch, when `status.json` could not take it.
    var hidesFailure: Bool
    var hidesLaneNotes: Bool
    var hidesOutdatedSummary: Bool

    public init(isRecording: Bool = false, work: MeetingWork? = nil, hasTranscript: Bool, hasSummary: Bool,
                status: MeetingStatus = .init(), message: String? = nil, damagedLanes: String? = nil,
                hidesFailure: Bool = false, hidesLaneNotes: Bool = false, hidesOutdatedSummary: Bool = false) {
        self.isRecording = isRecording
        self.work = work
        self.hasTranscript = hasTranscript
        self.hasSummary = hasSummary
        self.status = status
        self.message = message
        self.damagedLanes = damagedLanes
        self.hidesFailure = hidesFailure
        self.hidesLaneNotes = hidesLaneNotes
        self.hidesOutdatedSummary = hidesOutdatedSummary
    }
}

public struct MeetingCondition: Sendable, Equatable {
    public var state: MeetingState
    public var notes: [MeetingNote]

    public init(_ facts: MeetingFacts) {
        // A capture or a job hides the last failure and message; the notes about the sound stay.
        let isBusy = facts.isRecording || facts.work != nil
        var failure = facts.status.failure
        if isBusy || facts.hidesFailure || failure?.dismissedAt != nil { failure = nil }

        if facts.isRecording {
            state = .recording
        } else if let work = facts.work {
            switch work {
            case .saving: state = .saving
            case .waiting: state = .waiting
            case .transcribing: state = .transcribing
            case .summarizing: state = .summarizing
            }
        } else if !facts.hasTranscript {
            // A failed summary says nothing about a transcript that isn't there.
            if let failure, failure.step != .summary { state = .failed(failure.message) } else { state = .notTranscribed }
        } else if !facts.hasSummary {
            if let failure, failure.step == .summary {
                state = failure.wasHeldBack ? .notSent : .failed(failure.message)
            } else {
                state = .noSummary
            }
        } else {
            state = .ready
        }

        notes = []
        if !isBusy, let message = facts.message {
            notes.append(MeetingNote(kind: .message, title: message))
        }
        if let failure {
            notes.append(MeetingNote(kind: failure.wasHeldBack ? .notSent : .failure, title: failure.title, detail: failure.message,
                                     retry: Self.retry(failure, hasTranscript: facts.hasTranscript)))
        }
        if !isBusy, facts.hasTranscript, facts.hasSummary, facts.status.outdatedSummary, !facts.hidesOutdatedSummary {
            notes.append(MeetingNote(kind: .outdatedSummary, title: "Summary out of date", detail: "It is from the earlier transcript.",
                                     retry: failure?.step == .summary ? nil : .summarize))
        }
        guard !facts.hidesLaneNotes else { return }
        if facts.status.microphoneMissing {
            notes.append(MeetingNote(kind: .missingMicrophone, title: "Your microphone was not recorded"))
        }
        if let damaged = facts.damagedLanes {
            notes.append(MeetingNote(kind: .damagedLane, title: damaged))
        }
    }

    private static func retry(_ failure: MeetingFailure, hasTranscript: Bool) -> MeetingRetry? {
        switch (failure.step, failure.engine) {
        case (.summary, _): return hasTranscript ? .summarize : nil
        case (.transcription, .onDevice): return .transcribeOnDevice
        case (.transcription, .cloud): return .transcribeInCloud
        case (.transcription, nil), (.audio, _): return nil
        }
    }

    /// The state's words, else the first note's title.
    public var rowText: String? { state.words ?? notes.first?.title }

    /// The state and every note, for VoiceOver.
    public var spoken: String? {
        // "Summary not sent" is both the state and its note.
        let parts = ([state.words] + notes.map(\.title).filter { $0 != state.words }).compactMap { $0 }.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }
}
