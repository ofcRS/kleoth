import AppKit
import KleothCore
import SwiftUI

/// The slim bar's place in the page's mask: a hole while the bar shows, so that the window's own background is the bar.
/// A painted one has another colour than the page, which the desktop picture tints.
struct MeetingBarHole: View {
    @ObservedObject var bar: MeetingBarModel

    var body: some View {
        Rectangle()
            .fill(bar.isShown ? Color.clear : .black)
            .frame(height: CoverPlace.bar)
    }
}

/// The hairline under the slim bar.
struct MeetingBarLine: View {
    @ObservedObject var bar: MeetingBarModel

    var body: some View {
        Divider()
            .opacity(bar.isShown ? 1 : 0)
            .padding(.top, CoverPlace.bar - 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Thumbnail and title in the slim bar, or the bar for finding. In the toolbar: a click up there never gets to the page.
struct MeetingBarItem: ToolbarContent {
    let scroll: MeetingPageScroll
    let find: MeetingFind
    let title: String
    let cover: MeetingCover?
    let modifiedAt: Date?

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { button }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { button }
        }
        // Without the window's title the buttons would move to the left.
        ToolbarItem { Spacer() }
    }

    private var button: some View {
        ZStack(alignment: .leading) {
            MeetingBarButton(bar: scroll.bar, find: find, title: title, thumbnail: thumbnail, action: scroll.goToRest)
            MeetingFindBar(find: find, bar: scroll.bar)
        }
            // Its item is new too.
            .onAppear { scroll.fitBar() }
    }

    private var thumbnail: NSImage? {
        guard let cover, cover.image != nil else { return nil }
        return CoverThumbnailCache.thumbnail(url: cover.file, modifiedAt: modifiedAt, pixelSize: 200)
    }
}

private struct MeetingBarButton: View {
    @ObservedObject var bar: MeetingBarModel
    @ObservedObject var find: MeetingFind
    let title: String
    let thumbnail: NSImage?
    let action: () -> Void

    var body: some View {
        // The bar for finding takes its place.
        let isShown = bar.isShown && !find.isOn
        Button(action: action) {
            // No `Spacer` in here: AppKit would take the whole item for a space.
            HStack(spacing: KleothMetrics.spacingM) {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 50, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .opacity(bar.showsTitle ? 1 : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: bar.maxWidth, alignment: .leading)
        .clipped()
        .padding(.leading, KleothMetrics.spacingS)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .help(isShown ? MeetingText.backToTitle : "")
        .accessibilityLabel(MeetingText.backToTitle)
        .accessibilityHidden(!isShown)
    }
}

/// Clears the title bar of the window while a meeting's page is in it. The last page to go gives it back: the next one
/// comes before the old one goes.
struct MeetingPageWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Holder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Holder: NSView {
        private static let pages = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()

        override func viewWillMove(toWindow new: NSWindow?) {
            super.viewWillMove(toWindow: new)
            guard new !== window else { return }
            if let window { Self.add(-1, to: window) }
            if let new { Self.add(1, to: new) }
        }

        private static func add(_ change: Int, to window: NSWindow) {
            let count = (pages.object(forKey: window)?.intValue ?? 0) + change
            pages.setObject(count as NSNumber, forKey: window)
            guard window.titlebarAppearsTransparent != (count > 0) else { return }
            window.titlebarAppearsTransparent = count > 0
            window.titlebarSeparatorStyle = count > 0 ? .none : .automatic
        }

        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
