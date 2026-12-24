import SwiftUI
import AppKit
import KleothCore

/// The entries of the cover menu (design 2026-09-24 §3.5; plan 2026-09-25
/// `## Design` 4), wording unchanged from the old header tile: a failure line
/// and Try Again first; with a picture, its style · engine line, New Cover ▸,
/// Remove Cover and Show in Finder; without one, "Skipped…" when the scene
/// step said so, then Draw Cover ▸. One view, two doors: the picture's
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
