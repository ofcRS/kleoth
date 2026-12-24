import CoreGraphics

/// Keeps a meeting's page in its place. It tells the reader's scrolling from AppKit's: when the document gets shorter,
/// AppKit moves the page to its new end at once, before the page's views have their new size.
public struct CoverPageOffset: Sendable, Equatable {
    public struct Shape: Sendable, Equatable {
        /// Of the column.
        public var width: CGFloat
        /// Heights: of what is seen, and of the whole page.
        public var visible, page: CGFloat
        public var head: CoverPlace.Head

        public init(width: CGFloat, visible: CGFloat, page: CGFloat, head: CoverPlace.Head) {
            self.width = width
            self.visible = visible
            self.page = page
            self.head = head
        }

        fileprivate func hasLayout(of other: Shape) -> Bool {
            width == other.width && visible == other.visible && head == other.head
        }
    }

    private var place = CoverPlace.Place.rest
    /// Before it was cut to the page's end: narrow and wide again ends where it began.
    private var wanted: CGFloat = 0
    /// Where the page is.
    private var last: CGFloat = 0
    private var text: CGFloat?
    private var shape: Shape?

    public init() {}

    /// The clip moved. `text`: where the first text under the title is in the document. False: not the reader, the page has
    /// a shape that wasn't settled yet.
    @discardableResult
    public mutating func moved(to offset: CGFloat, _ shape: Shape, text: CGFloat?) -> Bool {
        guard shape == self.shape else { return false }
        // Under half a point it is AppKit, which puts the page on whole pixels.
        if abs(offset - last) >= 0.5 { note(offset, shape, text) }
        return true
    }

    /// The page was laid out. Nil: it is where it belongs.
    public mutating func settle(at offset: CGFloat, _ shape: Shape, text: CGFloat?) -> CGFloat? {
        let now = CoverPlace(width: shape.width, head: shape.head)
        let textMoved = text.flatMap { new in self.text.map { new - $0 } } ?? 0
        if let old = self.shape, old.hasLayout(of: shape) {
            // A higher window cuts first and gets its higher page after that.
            let waits = place != .below && last < wanted - 0.01 && abs(offset - last) < 0.5
            if abs(textMoved) < 0.01, !waits {
                // Only what is further down changed: the page stays, also pulled past an end, and also where AppKit put it
                // because it got shorter.
                if old.page != shape.page || abs(offset - last) >= 0.5 { note(offset, shape, text) }
                return nil
            }
            // A cut that was not for a new size of the window is no place to come back to.
            if old.page != shape.page { wanted = last }
        } else if let old = self.shape, old.head != shape.head {
            wanted = last
        }
        wanted = now.offset(keeping: place, from: wanted, textMoved: textMoved)
        if now.place(at: wanted) == .rest || place != .below && now.rest == 0 { place = .rest }
        let target = min(wanted, max(0, shape.page - shape.visible))
        last = target
        self.text = text
        self.shape = shape
        return abs(target - offset) > 0.01 ? target : nil
    }

    private mutating func note(_ offset: CGFloat, _ shape: Shape, _ text: CGFloat?) {
        place = CoverPlace(width: shape.width, head: shape.head).place(at: offset)
        wanted = offset
        last = offset
        self.text = text
        self.shape = shape
    }
}
