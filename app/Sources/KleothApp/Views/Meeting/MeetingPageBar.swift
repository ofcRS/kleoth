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

/// Thumbnail and title in the slim bar. In the toolbar: a click up there never gets to the page.
struct MeetingBarItem: ToolbarContent {
    let scroll: MeetingPageScroll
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
        MeetingBarButton(bar: scroll.bar, title: title, thumbnail: thumbnail, action: scroll.goToRest)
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
    let title: String
    let thumbnail: NSImage?
    let action: () -> Void

    var body: some View {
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
        .opacity(bar.isShown ? 1 : 0)
        .allowsHitTesting(bar.isShown)
        .help(bar.isShown ? MeetingText.backToTitle : "")
        .accessibilityLabel(MeetingText.backToTitle)
        .accessibilityHidden(!bar.isShown)
    }
}

/// Clears the title bar of the window while a meeting's page is in it. The window keeps its title, for the Window menu
/// and VoiceOver, but doesn't show it. The last page to go gives both back: the next one comes before the old one goes.
struct MeetingPageWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Holder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Holder: NSView {
        override func viewWillMove(toWindow new: NSWindow?) {
            super.viewWillMove(toWindow: new)
            guard new !== window else { return }
            if let window { TitleBar.of(window).pages -= 1 }
            if let new { TitleBar.of(new).pages += 1 }
        }

        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor private final class TitleBar {
        private static let bars = NSMapTable<NSWindow, TitleBar>.weakToStrongObjects()

        static func of(_ window: NSWindow) -> TitleBar {
            if let bar = bars.object(forKey: window) { return bar }
            let bar = TitleBar(window)
            bars.setObject(bar, forKey: window)
            return bar
        }

        private weak var window: NSWindow?
        private var title: NSKeyValueObservation?

        private init(_ window: NSWindow) { self.window = window }

        var pages = 0 {
            didSet {
                guard let window, (pages > 0) != (oldValue > 0) else { return }
                window.titlebarAppearsTransparent = pages > 0
                window.titlebarSeparatorStyle = pages > 0 ? .none : .automatic
                title = nil
                window.titleVisibility = pages > 0 ? .hidden : .visible
                guard pages > 0 else { return }
                // SwiftUI shows it again with every new title. `toolbar(removing: .title)` needs macOS 15.
                title = window.observe(\.titleVisibility) { window, _ in
                    MainActor.assumeIsolated { if window.titleVisibility != .hidden { window.titleVisibility = .hidden } }
                }
            }
        }
    }
}
