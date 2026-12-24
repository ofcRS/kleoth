import CoreGraphics

/// The top of a meeting's page: how high its cover is, where the page rests, and what stays where when the page changes
/// (design `docs/plans/2026-12-23-redesign.md` §4.3). An offset of 0 shows the whole picture; at rest a band of it is seen.
public struct CoverPlace: Sendable, Equatable {
    /// `aspect`: width ÷ height.
    public enum Head: Sendable, Equatable { case none, unreadable, picture(aspect: CGFloat) }

    /// Where the page is. `share`: of the way from the top to rest.
    public enum Place: Sendable, Equatable { case rest, above(share: CGFloat), below }

    public static let bandHeight: CGFloat = 190
    /// The toolbar's height: the slim bar lies under it.
    public static let bar: CGFloat = 52
    /// With Reduce Motion the still copy fades over this way up.
    public static let fade: CGFloat = 40

    /// Of the whole picture. As high as it is wide at most: a taller one is cut. Without a cover the toolbar's room.
    public let height: CGFloat
    /// What is seen at rest.
    public let band: CGFloat
    public let rest: CGFloat

    private let hasCover: Bool

    public init(width: CGFloat, head: Head) {
        switch head {
        case .none: height = Self.bar
        case .unreadable: height = Self.bandHeight
        case .picture(let aspect):
            let width = width.isFinite ? max(0, width) : 0
            height = aspect.isFinite && aspect > 0 ? min(width, (width / aspect).rounded()) : width
        }
        hasCover = head != .none
        band = hasCover ? min(Self.bandHeight, height) : height
        rest = height - band
    }

    // MARK: - The page changes

    public func place(at offset: CGFloat) -> Place {
        guard offset.isFinite else { return .rest }
        if hasCover ? abs(offset - rest) <= 0.5 : offset <= 4 { return .rest }
        return offset < rest ? .above(share: offset / rest) : .below
    }

    /// The page has this shape now, `place` and `offset` are from before it. `textMoved`: how far the first text under
    /// the title moved in the document. Below rest that text stays where it is seen.
    public func offset(keeping place: Place, from offset: CGFloat, textMoved: CGFloat) -> CGFloat {
        switch place {
        case .rest: return rest
        case .above(let share): return share * rest
        case .below:
            let kept = offset + textMoved
            return kept.isFinite ? max(rest, kept) : rest
        }
    }

    /// Home, Page Up, ↑: rest is a stop on the way up.
    public func stop(from offset: CGFloat, wanted: CGFloat) -> CGFloat {
        guard offset.isFinite, wanted.isFinite else { return rest }
        return max(0, offset > rest + 0.5 ? max(rest, wanted) : wanted)
    }

    // MARK: - The bar

    public func showsBar(at offset: CGFloat) -> Bool {
        hasCover ? height - offset < Self.bar : offset > 4
    }

    /// How wide the bar's thumbnail and title can be beside Copy and "…", which AppKit takes away when they don't fit.
    /// 50 is the thumbnail alone. With the sidebar hidden the window's buttons stand over the page too.
    public static func barWidth(column: CGFloat, isSidebarHidden: Bool) -> CGFloat {
        let width = min(560, column - (isSidebarHidden ? 340 : 190))
        return width < 160 ? 50 : width
    }

    // MARK: - The picture

    /// How far the picture is moved down in its box: so its exact middle is seen at every offset.
    public func pictureMove(at offset: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion, offset.isFinite else { return 0 }
        return max(0, min(height, offset)) / 2
    }

    /// Pulled past the top the picture grows from its bottom edge.
    public func stretch(at offset: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion, offset < 0, offset.isFinite, height > 0 else { return 1 }
        return 1 - offset / height
    }

    /// Of the still copy of the band that lies over the picture with Reduce Motion.
    public func stillCopyOpacity(at offset: CGFloat) -> CGFloat {
        guard offset.isFinite else { return 1 }
        return max(0, min(1, 1 - (rest - offset) / Self.fade))
    }
}
