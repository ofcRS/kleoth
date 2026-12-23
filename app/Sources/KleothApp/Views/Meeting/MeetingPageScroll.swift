import AppKit
import Combine
import KleothCore
import SwiftUI

/// Where the meeting page is scrolled to, and whether it follows the turn that is heard. The page holds it but doesn't
/// watch it.
@MainActor final class MeetingPageScroll: ObservableObject {
    /// The identifier of the page's `NSScrollView`.
    static let name = "meeting-page"
    static let ratingID = "rating"

    struct Target: Equatable {
        var id: String
        var anchor: UnitPoint
        /// Only to what is drawn already: elsewhere the way there isn't known yet.
        var isAnimated: Bool
        /// The same place twice scrolls twice.
        fileprivate var serial: Int
    }

    @Published private(set) var target: Target?
    /// On by a click on a time, or Play with the transcript on screen; off by scrolling by hand.
    var isFollowing = false

    private weak var view: NSScrollView?
    private weak var transcript: NSView?
    private var byHand: AnyCancellable?
    private var serial = 0

    /// Asked when Play is pressed, never watched.
    var transcriptIsOnScreen: Bool {
        guard let view, let transcript else { return false }
        var seen = view.contentView.bounds
        seen.origin.y += view.contentInsets.top
        seen.size.height -= view.contentInsets.top + MeetingPageMetrics.bottomPadding
        return transcript.convert(transcript.bounds, to: view.contentView).intersects(seen)
    }

    /// Selected words of the page: a text view that can't be edited.
    var hasSelectedWords: Bool {
        guard let text = view?.window?.firstResponder as? NSTextView else { return false }
        return !text.isEditable
    }

    // MARK: - Our own scrolling

    /// The turn's first line at a third of the height.
    func show(turn: Int, isDrawn: Bool) {
        go(to: MeetingTranscriptSection.turnID(turn), anchor: UnitPoint(x: 0.5, y: 0.33), isAnimated: isDrawn)
    }

    func showRating() {
        isFollowing = false
        go(to: Self.ratingID, anchor: .center, isAnimated: false)
    }

    private func go(to id: String, anchor: UnitPoint, isAnimated: Bool) {
        serial += 1
        target = Target(id: id, anchor: anchor, isAnimated: isAnimated, serial: serial)
    }

    // MARK: - Scrolling by hand

    /// A page with the focus doesn't scroll by these keys itself. False for any other key.
    func scroll(by key: KeyEquivalent) -> Bool {
        guard let view, let document = view.documentView else { return false }
        let clip = view.contentView, top = -view.contentInsets.top
        let bottom = max(top, document.frame.height + view.contentInsets.bottom - clip.bounds.height)
        let y: CGFloat
        switch key {
        case .pageDown, .pageUp:
            isFollowing = false
            if key == .pageDown { view.pageDown(nil) } else { view.pageUp(nil) }
            return true
        case .downArrow: y = clip.bounds.minY + 40
        case .upArrow: y = clip.bounds.minY - 40
        case .home: y = top
        case .end: y = bottom
        default: return false
        }
        isFollowing = false
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(y, top), bottom)))
        view.reflectScrolledClipView(clip)
        return true
    }

    fileprivate func attach(_ marker: NSView, _ part: MeetingPageMarker.Part) {
        guard part == .page else { return transcript = marker }
        guard let view = marker.enclosingScrollView, view !== self.view else { return }
        self.view = view
        view.identifier = NSUserInterfaceItemIdentifier(Self.name)
        // A page further must not skip the lines behind the player.
        view.verticalPageScroll += MeetingPageMetrics.bottomPadding
        // Trackpad, wheel and scroller; never our own `scrollTo`.
        byHand = NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification, object: view)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.isFollowing = false } }
    }
}

/// Tells `MeetingPageScroll` which AppKit view the page, or its transcript, is.
struct MeetingPageMarker: NSViewRepresentable {
    enum Part { case page, transcript }

    let part: Part
    let scroll: MeetingPageScroll

    func makeNSView(context: Context) -> NSView { Marker(part, scroll) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        private let part: Part
        private let scroll: MeetingPageScroll

        init(_ part: Part, _ scroll: MeetingPageScroll) {
            self.part = part
            self.scroll = scroll
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { scroll.attach(self, part) }
        }
    }
}

/// Scrolls the page to its target, and is alone in watching for one.
struct MeetingPageScroller: View {
    @ObservedObject private var scroll: MeetingPageScroll
    private let proxy: ScrollViewProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(scroll: MeetingPageScroll, proxy: ScrollViewProxy) {
        self.scroll = scroll
        self.proxy = proxy
    }

    var body: some View {
        Color.clear
            // Here, not where the target is set: a turn drawn in the same step has no place before.
            .onChange(of: scroll.target) { _, target in
                guard let target else { return }
                withAnimation(target.isAnimated && !reduceMotion ? .easeInOut(duration: 0.25) : nil) {
                    proxy.scrollTo(target.id, anchor: target.anchor)
                }
            }
    }
}
