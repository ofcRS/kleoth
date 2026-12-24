import CoreGraphics

/// Which columns Kleoth's window shows, and how wide they are. SwiftUI hides no sidebar for lack of room: it cuts the
/// content on both sides.
public struct WindowColumns: Sendable, Equatable {
    /// 222 and the margin macOS 26 puts around it.
    public static let sidebar: CGFloat = 230
    public static let list: ClosedRange<CGFloat> = 260...420
    public static let firstList: CGFloat = 304
    public static let page: CGFloat = 440
    /// From here on there is room for all three.
    public static let all: CGFloat = 1_000
    public static let minimum = CGSize(width: 760, height: 520)
    public static let first = CGSize(width: 1_180, height: 780)

    public private(set) var showsSidebar: Bool
    /// Kept for the next time. A sidebar hidden by a narrow window isn't.
    public private(set) var isHiddenByUser: Bool
    private var window: CGFloat
    /// Opened by the user where there is no room for it.
    private var isForced = false

    public init(window: CGFloat, isHiddenByUser: Bool) {
        self.window = window
        self.isHiddenByUser = isHiddenByUser
        showsSidebar = window >= Self.all && !isHiddenByUser
    }

    public mutating func resized(to width: CGFloat) {
        window = width
        if width >= Self.all { isForced = false }
        showsSidebar = isForced || (width >= Self.all && !isHiddenByUser)
    }

    /// The user shows or hides it. The width the window should get for that; nil: it stays.
    public mutating func set(sidebar isShown: Bool) -> CGFloat? {
        showsSidebar = isShown
        let hasRoom = window >= Self.all
        isForced = isShown && !hasRoom
        if isShown { isHiddenByUser = false } else if hasRoom { isHiddenByUser = true }
        return isForced ? Self.all : nil
    }

    /// The page keeps its width, the list gives way.
    public func list(wanted: CGFloat) -> CGFloat {
        let wanted = wanted.isFinite ? wanted : Self.firstList
        let room = window - (showsSidebar ? Self.sidebar : 0) - Self.page - 1
        return max(Self.list.lowerBound, min(wanted, Self.list.upperBound, room))
    }

    /// Wider to the right, moved to the left where the screen ends.
    public static func frame(_ frame: CGRect, width: CGFloat, screen: CGRect) -> CGRect {
        var frame = frame
        frame.size.width = max(frame.width, min(width, screen.width))
        if frame.maxX > screen.maxX { frame.origin.x = min(frame.minX, max(screen.minX, screen.maxX - frame.width)) }
        return frame
    }

    /// The first opening with a sidebar: a window saved by an earlier version is too narrow for it. Nil: it stays.
    public static func firstFrame(_ frame: CGRect, screen: CGRect, wasWidened: Bool) -> CGRect? {
        guard !wasWidened, frame.width < first.width else { return nil }
        let wider = self.frame(frame, width: first.width, screen: screen)
        return wider == frame ? nil : wider
    }
}
