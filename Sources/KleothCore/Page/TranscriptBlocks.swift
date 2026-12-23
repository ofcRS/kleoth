import Foundation

/// The parts a page draws a transcript in, one per turn of the main loop. 25
/// turns take under 0.1 s (stage 4 plan, Task 0); 50 take up to 0.3 s.
public struct TranscriptBlocks: Sendable, Equatable {
    public static let size = 25
    private let total: Int

    public init(turns: Int) { total = turns }

    public var count: Int { (total + Self.size - 1) / Self.size }

    public func turns(in block: Int) -> Range<Int> {
        block * Self.size..<min(total, (block + 1) * Self.size)
    }

    /// How many must be drawn to scroll to `turn`: its own and the next, or
    /// there is nothing under it and it stays at the bottom.
    public func needed(toShow turn: Int) -> Int { min(turn / Self.size + 2, count) }
}
