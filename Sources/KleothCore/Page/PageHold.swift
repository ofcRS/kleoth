import CoreGraphics

/// Keeps a turn where it is on the screen while what stands above it is still drawn, and may get another height than was held for it.
/// `CoverPageOffset` answers for the texts above the transcript: how far that one moved the page is subtracted here.
public struct PageHold: Sendable, Equatable {
    /// The turn's place in the document, as it was drawn last.
    private var turn: CGFloat?
    private var kept: CGFloat = 0

    public init() {}

    /// `CoverPageOffset` moved the page.
    public mutating func keeperMoved(by distance: CGFloat) { kept += distance }

    /// Before each frame. How much further the page has to go. 0 the first time, and also after the reader scrolled: that moves no turn.
    public mutating func settle(turn now: CGFloat) -> CGFloat {
        defer {
            turn = now
            kept = 0
        }
        return turn.map { now - $0 - kept } ?? 0
    }
}
