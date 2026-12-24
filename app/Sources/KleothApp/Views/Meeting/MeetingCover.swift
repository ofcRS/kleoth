import AppKit
import KleothCore
import SwiftUI

/// A meeting's picture, as its page shows it.
@MainActor struct MeetingCover {
    let file: URL
    /// Nil when the file can't be read: damaged, or put in the Trash a moment ago.
    let image: NSImage?

    /// One decode per picture, whatever the page's width: a cover is at most 1536 px wide.
    init(_ file: URL, modifiedAt: Date?) {
        self.file = file
        image = CoverThumbnailCache.thumbnail(url: file, modifiedAt: modifiedAt, pixelSize: 2048)
    }

    var head: CoverPlace.Head {
        guard let size = image?.size, size.height > 0 else { return .unreadable }
        return .picture(aspect: size.width / size.height)
    }
}

/// The room at the page's top, as high as the whole picture at the width it gets: also right beside a scroll bar that
/// always shows. Without a cover, the toolbar's.
struct MeetingCoverBox: Layout {
    let head: CoverPlace.Head

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: CoverPlace(width: width, head: head).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
