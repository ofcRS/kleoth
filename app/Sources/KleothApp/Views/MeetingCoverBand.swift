import SwiftUI
import AppKit
import KleothCore

/// The entries of the cover menu (design 2026-09-24 §3.5; plan 2026-09-25
/// `## Design` 4), wording unchanged from the old header tile: a failure line
/// and Try Again first; with a picture, its style · engine line, New Cover ▸,
/// Remove Cover and Show in Finder; without one, "Skipped…" when the scene
/// step said so, then Draw Cover ▸. One view, two doors: the band's
/// right-click and the page's "…" (`MeetingCoverMenu`).
///
/// Every entry that changes a cover is disabled while there is no engine: a
/// demo launch shows its folder's pictures with Covers Off, and nothing can be
/// drawn or removed there, so no film shows a live-looking item that does
/// nothing. Show in Finder only reads, so it stays enabled.
struct MeetingCoverMenuItems: View {
    @EnvironmentObject private var covers: CoverController
    /// Names the AI that writes the scene (`aiInUse`).
    @EnvironmentObject private var controller: RecordingController

    let meeting: RecentMeeting
    /// Whether the page has loaded a summary. The scene is written from the
    /// summary, never the transcript, so Draw Cover needs one.
    let hasSummary: Bool
    /// The meeting's `cover.json`, read once by the caller.
    let record: CoverRecord?
    /// In "…": without what stands elsewhere there (the info button names look
    /// and engine, the menu itself has Show in Finder).
    var isShort = false
    /// The rating row is further down the page.
    var scrollToRating: (() -> Void)?

    var body: some View {
        let isBusy = covers.isBusy(meeting.directory)
        let canDraw = covers.engine != nil
        // A queued Try Again keeps its old failure until its job starts; the
        // spinner wins, so no stale line or a second Try Again meanwhile.
        let failure = isBusy ? nil : covers.failure(for: meeting.directory)

        if let failure {
            Text(failure)
            Button("Try Again") { covers.draw([meeting]) }
                .disabled(!canDraw)
            Divider()
        }
        if let picture = meeting.coverImageURL {
            if !isShort { Text(pictureLine) }
            Menu("New Cover") { styleButtons(isBusy: isBusy) }
                .disabled(!canDraw)
            whoGetsWhat
            switch covers.ratingState(for: meeting.directory) {
            case .dismissed, .rated:
                Button("Rate This Cover…") {
                    covers.reopenRating(in: meeting.directory)
                    scrollToRating?()
                }
            case .none, .ask:
                EmptyView()
            }
            // Not while a cover job is queued or running: it would install
            // its picture over the `removed` record afterwards, undoing the
            // removal (and its guard against the automatic hook) at the
            // price of a paid call.
            Button("Remove Cover") { covers.remove(meeting) }
                .disabled(isBusy || !canDraw)
            if !isShort {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([picture]) }
            }
        } else {
            if record?.state == .skipped {
                Text("Skipped: the meeting looked personal")
            }
            // The scene is written from the summary.
            Menu("Draw Cover") { styleButtons(isBusy: isBusy) }
                .disabled(!hasSummary || !canDraw)
            whoGetsWhat
        }
    }

    /// Under the command, grey, as in "…".
    @ViewBuilder
    private var whoGetsWhat: some View {
        if let engine = covers.engine {
            let lines = MeetingText.menuLines([SettingsText.covers(engine: engine, summaryAI: controller.aiInUse(.summary))])
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
        }
    }

    /// New Cover ▸ / Draw Cover ▸: an explicit pick wins over the Look
    /// setting, Random included (`CoverStyleChoice`). Disabled while this
    /// meeting's cover is being drawn: the controller would ignore it anyway.
    @ViewBuilder
    private func styleButtons(isBusy: Bool) -> some View {
        Button("Random Look") { covers.draw([meeting], style: .random) }
            .disabled(isBusy)
        Divider()
        ForEach(CoverStyle.allCases) { style in
            Button(style.displayName) { covers.draw([meeting], style: .fixed(style)) }
                .disabled(isBusy)
        }
    }

    /// "Film poster · Codex" from `cover.json`. A picture the user
    /// dropped into the folder has no record naming either, so it says "Cover".
    private var pictureLine: String {
        let parts = [
            record?.style.map(CoverStyle.displayName(forStored:)),
            record?.engine.flatMap(CoverEngine.init(rawValue:))?.displayName,
        ].compactMap { $0 }
        return parts.isEmpty ? "Cover" : parts.joined(separator: " · ")
    }
}

/// Cover ▸ in the page's "…". Nothing with Covers off.
struct MeetingCoverMenu: View {
    @EnvironmentObject private var covers: CoverController

    private let meeting: RecentMeeting
    private let hasSummary: Bool
    private let scrollToRating: (() -> Void)?

    init(meeting: RecentMeeting, hasSummary: Bool, scrollToRating: (() -> Void)?) {
        self.meeting = meeting
        self.hasSummary = hasSummary
        self.scrollToRating = scrollToRating
    }

    var body: some View {
        if covers.showsCovers {
            Menu("Cover") {
                MeetingCoverMenuItems(
                    meeting: meeting, hasSummary: hasSummary, record: covers.record(for: meeting.directory),
                    isShort: true, scrollToRating: scrollToRating)
            }
        }
    }
}

/// The cover across the top of the meeting page (plan 2026-09-25 `## Design`
/// 1, 3, 4): the picture cropped to a 2:1 band the width of the pane, sliding
/// slower than the page (`CoverHeroGeometry`), a click for the full-size
/// picture (the page's Quick Look panel), the cover menu on right-click.
/// Shown only with a picture.
struct MeetingCoverBand: View {
    @EnvironmentObject private var covers: CoverController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let meeting: RecentMeeting
    let picture: URL
    /// The detail pane's width, which sets the band's height. The band itself
    /// spans the width it is offered, edge to edge (see `body`).
    let width: CGFloat
    let hasSummary: Bool
    /// Set on click; `MeetingDetailView` shows it with `.quickLookPreview`.
    @Binding var previewURL: URL?
    /// After Rate This Cover… in the right-click menu.
    var scrollToRating: (() -> Void)?

    /// One decode per picture, whatever the pane's width: the source is at
    /// most a 1536 px JPEG (ImageIO never scales a thumbnail past its source),
    /// so the full file is decoded, and any pane gets every pixel there is. A size that followed the
    /// width would decode again at every step of a live resize, each step a
    /// new cache key.
    private static let bandPixelSize = 2048

    var body: some View {
        let height = CoverHeroGeometry.bandHeight(forWidth: width)
        let pictureHeight = CoverHeroGeometry.pictureHeight(bandHeight: height)
        // The band always sits in the meeting page's scroll view, which
        // `.scrollView` measures. Under Reduce Motion `CoverHeroGeometry`
        // returns no offset and no stretch (its rule is the only gate).
        let still = reduceMotion
        let record = covers.record(for: meeting.directory)
        // Through the same cache the rows use — the key carries the mtime,
        // so New Cover is a new key.
        let image = CoverThumbnailCache.thumbnail(
            url: picture, modifiedAt: meeting.coverModifiedAt, pixelSize: Self.bandPixelSize)

        // The band takes the width it is offered — the scroll content's, which
        // a legacy scroller ("Show scroll bars: Always") makes narrower than
        // the pane — and only its height comes from the pane's width. The
        // picture rides on it as an overlay, so it can never widen the page.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        // At least the band's width (fill) and taller than the
                        // band by the reveal on each side, centred on it, so the
                        // slide below never uncovers the background — whatever the
                        // picture's aspect (a dropped-in `cover.png` need not be square).
                        .frame(height: pictureHeight)
                        // The picture's own top sits `reveal` above the band's, so
                        // the band's minY is the picture's plus the reveal.
                        .visualEffect { content, proxy in
                            content.offset(y: CoverHeroGeometry.pictureOffset(
                                minY: proxy.frame(in: .scrollView).minY + CoverHeroGeometry.reveal, reduceMotion: still))
                        }
                } else {
                    // The file is there but unreadable (a damaged drop-in, or it
                    // went to the Trash between the list reload and this render):
                    // a quiet band, and the menu still offers Remove Cover.
                    Color.primary.opacity(0.06)
                }
            }
            .clipped()
            // Pulled past the top: grow about the bottom edge to fill the gap.
            .visualEffect { content, proxy in
                content.scaleEffect(CoverHeroGeometry.stretchScale(
                    minY: proxy.frame(in: .scrollView).minY, bandHeight: height, reduceMotion: still), anchor: .bottom)
            }
            .contentShape(Rectangle())
            .onTapGesture { previewURL = picture }
            // The picture is one button to VoiceOver, with the click's action.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Meeting cover, show full size")
            .accessibilityValue(record?.legend ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { previewURL = picture }
            .contextMenu {
                MeetingCoverMenuItems(meeting: meeting, hasSummary: hasSummary, record: record, scrollToRating: scrollToRating)
            }
            // What the picture shows and what each thing stands for.
            .help(record?.legend ?? "")
    }
}
