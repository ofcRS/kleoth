import Foundation

/// What the card shows (design §3.8).
public enum LiveCheckPhase: Sendable, Equatable {
    /// No card.
    case hidden
    /// A short notice, nothing sent ("No meeting is recording").
    case notice(String)
    /// Transcribing the tail with Scribe.
    case transcribing(since: Date)
    /// Waiting for the agent.
    case asking(since: Date)
    case answered(LiveCheckAnswer)
    /// The reason in the card's words; `canRetry` offers Retry.
    case failed(reason: String, canRetry: Bool)

    public var isInFlight: Bool {
        switch self {
        case .transcribing, .asking: return true
        default: return false
        }
    }
}

/// The press logic (design §3.4), pure: one request in flight per meeting;
/// a press while it runs brings the card forward instead of sending again; a
/// press on a card that shows a result dismisses it; a press with no card
/// asks — or explains why it can't.
public struct LiveCheckMachine: Sendable, Equatable {
    public private(set) var phase: LiveCheckPhase = .hidden
    /// Whether the card is on screen. In flight it can be hidden (✕ cancels,
    /// so in practice only before the first show) and a press brings it back.
    public private(set) var cardVisible = false
    /// The request the phase belongs to: every start (a press or Retry) takes
    /// a new one. A result is applied only with its own request's id, so one
    /// that was closed and still finished (its reply was already in when ssh
    /// was killed) never lands in the next request's card.
    public private(set) var requestId = 0

    public init() {}

    public enum Effect: Sendable, Equatable {
        /// Start a request (transcribe, then ask).
        case start
        /// Show the card, or bring it to the front.
        case show
        case hide
        /// Kill the request in flight.
        case cancel
    }

    /// The hotkey. `problem` = why nothing can be asked right now (not
    /// configured, no ElevenLabs key, no meeting recording), in the
    /// notice's words; nil = ask.
    public mutating func press(problem: String?, now: Date = Date()) -> [Effect] {
        if phase.isInFlight {
            cardVisible = true
            return [.show]
        }
        if cardVisible {
            phase = .hidden
            cardVisible = false
            return [.hide]
        }
        if let problem {
            phase = .notice(problem)
            cardVisible = true
            return [.show]
        }
        phase = .transcribing(since: now)
        cardVisible = true
        requestId &+= 1
        return [.start, .show]
    }

    /// The transcript is ready; the message is on its way to the agent.
    /// Returns whether it applied (`request` is the one in flight).
    @discardableResult
    public mutating func asking(request: Int, now: Date = Date()) -> Bool {
        guard request == requestId, case .transcribing = phase else { return false }
        phase = .asking(since: now)
        return true
    }

    @discardableResult
    public mutating func answered(_ answer: LiveCheckAnswer, request: Int) -> Bool {
        guard request == requestId, phase.isInFlight else { return false }
        phase = .answered(answer)
        return true
    }

    @discardableResult
    public mutating func failed(_ reason: String, canRetry: Bool, request: Int) -> Bool {
        guard request == requestId, phase.isInFlight else { return false }
        phase = .failed(reason: reason, canRetry: canRetry)
        return true
    }

    /// The card's Retry. `asking` = the transcript is still good and only the
    /// agent step runs again.
    public mutating func retry(asking: Bool, now: Date = Date()) -> [Effect] {
        guard case .failed(_, true) = phase else { return [] }
        phase = asking ? .asking(since: now) : .transcribing(since: now)
        cardVisible = true
        requestId &+= 1
        return [.start, .show]
    }

    /// The ✕, or a superseding event: a request in flight is cancelled.
    public mutating func close() -> [Effect] {
        let inFlight = phase.isInFlight
        phase = .hidden
        cardVisible = false
        return inFlight ? [.cancel, .hide] : [.hide]
    }

    /// The card's own timer (an answer's `live_check_card_seconds`, a
    /// notice's few seconds): hides only what the timer was set for.
    public mutating func expire(_ shown: LiveCheckPhase) -> [Effect] {
        guard phase == shown, !phase.isInFlight, cardVisible else { return [] }
        phase = .hidden
        cardVisible = false
        return [.hide]
    }
}
