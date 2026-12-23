import Foundation

/// Which turn is heard at a moment.
public struct TranscriptTimeline: Sendable, Equatable {
    /// Starts in order of time.
    private let starts: [Double]
    /// For each start the latest turn that began by then. Turns of two people
    /// overlap, so a later turn can begin a little before the one above it.
    private let turns: [Int]

    public init(_ transcript: Transcript) {
        let timed = transcript.utterances.enumerated().compactMap { index, turn in
            turn.start.flatMap { $0.isFinite ? (start: $0, turn: index) : nil }
        }.sorted { ($0.start, $0.turn) < ($1.start, $1.turn) }
        starts = timed.map(\.start)
        var latest = 0
        turns = timed.map { latest = max(latest, $0.turn); return latest }
    }

    /// Nil before the first turn, and without times.
    public func turn(at seconds: Double) -> Int? {
        guard seconds.isFinite else { return nil }
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= seconds { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : turns[low - 1]
    }
}
