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

/// The whole picture. The page moves at half its speed over it, so the exact middle is seen at every offset
/// (`CoverPlace`). A click opens it full size, a right-click the cover menu.
struct MeetingCoverPicture: View {
    @EnvironmentObject private var covers: CoverController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let meeting: RecentMeeting
    let cover: MeetingCover
    let hasSummary: Bool
    let open: () -> Void
    /// After Rate This Cover… in the right-click menu.
    let scrollToRating: () -> Void

    var body: some View {
        let record = covers.record(for: meeting.directory)
        Group {
            if let image = cover.image {
                // Not a tap gesture: that got no clicks in the 56 pt under the toolbar.
                Button(action: open) { picture(image) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Meeting cover, show full size")
            } else {
                Color.primary.opacity(0.06)
                    .contentShape(Rectangle())
                    .accessibilityElement()
                    .accessibilityLabel("Meeting cover")
            }
        }
        .accessibilityValue(record?.legend ?? "")
        // After the title, before everything else.
        .accessibilitySortPriority(1)
        .contextMenu {
            MeetingCoverMenuItems(meeting: meeting, hasSummary: hasSummary, record: record, scrollToRating: scrollToRating)
        }
        // What the picture shows and what each thing stands for.
        .help(record?.legend ?? "")
    }

    private func picture(_ image: NSImage) -> some View {
        GeometryReader { box in
            let place = CoverPlace(width: box.size.width, head: cover.head), still = reduceMotion || MeetingPageModel.demoReducesMotion
            fill(image, height: box.size.height)
                .visualEffect { content, proxy in
                    content.offset(y: place.pictureMove(at: -proxy.frame(in: .scrollView).minY, reduceMotion: still))
                }
                .overlay(alignment: .bottom) {
                    if still {
                        // The band as it is at rest, for the whole picture doesn't move.
                        fill(image, height: place.band)
                            .clipped()
                            .visualEffect { content, proxy in
                                content.opacity(place.stillCopyOpacity(at: place.rest - proxy.frame(in: .scrollView).minY))
                            }
                    }
                }
                .overlay(alignment: .top) { MeetingToolbarShade() }
                .clipped()
                .visualEffect { content, proxy in
                    content.scaleEffect(place.stretch(at: -proxy.frame(in: .scrollView).minY, reduceMotion: still), anchor: .bottom)
                }
        }
        .contentShape(Rectangle())
    }

    private func fill(_ image: NSImage, height: CGFloat) -> some View {
        // Clear, so that a picture that is cut never widens the page.
        Color.clear
            .frame(height: height)
            .overlay {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
    }
}

/// Before macOS 26 the toolbar's buttons have no glass, and "Copy" can't be read on a dark picture. This stays at the
/// window's top and is cut with the picture: it never lies over the text.
private struct MeetingToolbarShade: View {
    var body: some View {
        if #available(macOS 26, *) {
            EmptyView()
        } else {
            let color = Color(nsColor: .windowBackgroundColor)
            // Even behind the buttons, whose lower edge is at 40 pt.
            LinearGradient(
                stops: [.init(color: color.opacity(0.85), location: 0), .init(color: color.opacity(0.8), location: 0.5), .init(color: color.opacity(0), location: 1)],
                startPoint: .top, endPoint: .bottom)
                .frame(height: 84)
                .visualEffect { content, proxy in content.offset(y: max(0, -proxy.frame(in: .scrollView).minY)) }
        }
    }
}
