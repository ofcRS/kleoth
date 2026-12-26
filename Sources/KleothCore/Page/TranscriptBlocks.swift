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

    /// In which order those that aren't drawn yet are: the turn's own and its neighbours, then from the top.
    public func order(first turn: Int, drawn: Set<Int>) -> [Int] {
        let own = min(max(0, turn / Self.size), max(0, count - 1))
        let first = [own, own + 1, own - 1].filter { (0..<count).contains($0) }
        return (first + (0..<count).filter { !first.contains($0) }).filter { !drawn.contains($0) }
    }

    /// Blocks with marks, a few at a time: the one with the current turn alone and first, then those near it.
    public func marking(_ blocks: Set<Int>, around turn: Int?, step: Int = 4) -> [[Int]] {
        let own = turn.map { $0 / Self.size } ?? 0
        let rest = blocks.subtracting([own]).sorted { (abs($0 - own), $0) < (abs($1 - own), $1) }
        return (blocks.contains(own) ? [[own]] : []) + stride(from: 0, to: rest.count, by: step).map { Array(rest[$0..<min(rest.count, $0 + step)]) }
    }
}
