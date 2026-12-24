import AppKit
import Combine
import KleothCore
import SwiftUI

/// The slim bar at the top of a page that is scrolled. Its own object: what changes here lays no page out.
@MainActor final class MeetingBarModel: ObservableObject {
    @Published fileprivate(set) var isShown = false
    /// The page's own title is under the bar.
    @Published fileprivate(set) var showsTitle = false
    /// Of its button. 50 is the thumbnail alone.
    @Published fileprivate(set) var maxWidth: CGFloat = 50
}

/// Where the meeting page is scrolled to, and whether it follows the turn that is heard. The page holds it but doesn't
/// watch it. It alone sets the page's offset, inside the layout pass, so no frame shows another place. An offset of 0 is
/// the top of the whole picture, under the toolbar.
@MainActor final class MeetingPageScroll: ObservableObject {
    /// The identifier of the page's `NSScrollView`.
    static let name = "meeting-page"
    static let ratingID = "rating"

    struct Target: Equatable {
        var id: String
        var anchor: UnitPoint
        var isAnimated: Bool
        /// The same place twice scrolls twice.
        fileprivate var serial: Int
    }

    @Published private(set) var target: Target?
    /// On by a click on a time, or Play with the transcript on screen; off by scrolling by hand.
    var isFollowing = false
    let bar = MeetingBarModel()

    /// What is at the page's top. Set as the page is drawn, before it is laid out.
    var head = CoverPlace.Head.none

    private weak var view: NSScrollView?
    private var markers: [MeetingPageMarker.Part: Weak] = [:]
    private var watching: Set<AnyCancellable> = []
    private var serial = 0

    private struct Weak { weak var view: NSView? }

    /// Asked when Play is pressed, never watched.
    var transcriptIsOnScreen: Bool {
        guard let view, let transcript = markers[.transcript]?.view else { return false }
        var seen = view.contentView.bounds
        seen.origin.y += CoverPlace.bar
        seen.size.height -= CoverPlace.bar + MeetingPageMetrics.bottomPadding
        return transcript.convert(transcript.bounds, to: view.contentView).intersects(seen)
    }

    /// Selected words of the page: a text view that can't be edited.
    var hasSelectedWords: Bool {
        guard let text = view?.window?.firstResponder as? NSTextView else { return false }
        return !text.isEditable
    }

    // MARK: - Its place

    private var keeper = CoverPageOffset()
    private var isPlacing = false
    private var settlesSoon = false
    private var beforeCommit: BeforeCommit?

    /// Of the column: on macOS 26 the document also lies under the sidebar.
    var width: CGFloat { markers[.page]?.view?.frame.width ?? 0 }
    var place: CoverPlace { CoverPlace(width: width, head: head) }
    /// Where the page opens.
    var rest: CGFloat { place.rest }
    /// Nil before the page is in its window. These are for a demo's checks.
    var offset: CGFloat? { view?.contentView.bounds.minY }
    var end: CGFloat { view.map { max(0, shape($0).page - shape($0).visible) } ?? 0 }

    private func shape(_ view: NSScrollView) -> CoverPageOffset.Shape {
        .init(width: width, visible: view.contentView.bounds.height, page: view.documentView?.frame.height ?? 0, head: head)
    }

    /// Where what comes after title, facts and state lines begins.
    private var textY: CGFloat? { markers[.top]?.view.map { place.height + $0.frame.height } }
    private var titleEnd: CGFloat? { markers[.title]?.view.map { place.height + Self.titleTop(head) + $0.frame.height } }

    /// The space between the picture and the title.
    static func titleTop(_ head: CoverPlace.Head) -> CGFloat { head == .none ? 0 : KleothMetrics.spacingL }

    /// Rest of the picture as it is drawn now: `head` is new a moment before the page is laid out for it.
    var shownRest: CGFloat? { markers[.picture]?.view.map { max(0, $0.frame.height - CoverPlace.bandHeight) } }

    /// The same as `textY`, but where the views are now.
    var shownTextY: CGFloat? {
        guard let marker = markers[.top]?.view, let document = view?.documentView, marker.isDescendant(of: document) else { return nil }
        return marker.convert(marker.bounds, to: document).maxY
    }

    /// The document, the page in it and its parts get their new sizes one after the other in one layout pass. In between,
    /// the page is not where the last of them will put it.
    private var isLaidOut: Bool {
        guard let page = markers[.page]?.view, let picture = markers[.picture]?.view, let document = view?.documentView else { return false }
        return page.frame.width > 0 && abs(page.frame.height - document.frame.height) < 1 && abs(picture.frame.height - place.height) < 1
            && abs((shownTextY ?? 0) - (textY ?? 0)) < 1
    }

    /// The page was laid out: put it where it belongs. Each part tells when it gets another size; one that
    /// only moves doesn't, so the page also looks once after the layout.
    fileprivate func settle() {
        if isLaidOut { settleNow() } else { settleSoon() }
    }

    private func settleNow() {
        guard let view, width > 0 else { return }
        let clip = view.contentView
        if let offset = keeper.settle(at: clip.bounds.minY, shape(view), text: textY) {
            isPlacing = true
            clip.setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: offset))
            view.reflectScrolledClipView(clip)
            isPlacing = false
        }
        let width = CoverPlace.barWidth(column: width, isSidebarHidden: isSidebarHidden)
        if bar.maxWidth != width {
            bar.maxWidth = width
            fitBar()
        }
        updateBar()
    }

    /// After the layout, but in the same frame.
    private func settleSoon() { settlesSoon = true }

    private func settleIfAsked() {
        glidesFrom = nil
        guard settlesSoon else { return }
        settlesSoon = false
        settleNow()
    }

    /// The clip moved: the reader, a key, a click on a time, or AppKit on its own.
    private func moved() {
        guard let view, !isPlacing else { return }
        if let from = glidesFrom {
            glidesFrom = nil
            let clip = view.contentView, to = clip.bounds.minY
            isPlacing = true
            clip.setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: from))
            isPlacing = false
            return scroll(to: to, isAnimated: true)
        }
        // A shape we didn't see yet: its markers tell in a moment, or never.
        if !keeper.moved(to: view.contentView.bounds.minY, shape(view), text: textY) { settleSoon() }
        updateBar()
    }

    private var isSidebarHidden: Bool {
        guard let page = markers[.page]?.view, page.window != nil else { return false }
        return page.convert(page.bounds, to: nil).minX < 100
    }

    private var fitting: Task<Void, Never>?

    /// The window can get much narrower in one step. Then AppKit puts items behind a » before the bar has its new width,
    /// and doesn't look again. A changed priority makes it look; a low one leaves Copy and "…" where they are.
    func fitBar() {
        fitting?.cancel()
        fitting = Task { [weak self] in
            for wait in [0, 0.1, 0.3, 0.6] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let items = self?.view?.window?.toolbar?.items else { return }
                if wait > 0, items.allSatisfy({ $0.isVisible || $0.view == nil }) { return }
                for item in items where item.isNavigational && !item.itemIdentifier.rawValue.hasPrefix("com.apple.") {
                    // Behind the » its view is in no window, so nobody else lays it out.
                    item.view?.layoutSubtreeIfNeeded()
                    let low = NSToolbarItem.VisibilityPriority.low
                    item.visibilityPriority = item.visibilityPriority == low ? .init(rawValue: low.rawValue + 1) : low
                }
            }
        }
    }

    private func updateBar() {
        guard let view else { return }
        let offset = view.contentView.bounds.minY
        let isShown = place.showsBar(at: offset)
        if bar.isShown != isShown { bar.isShown = isShown }
        guard let title = titleEnd else { return }
        let showsTitle = title - offset < CoverPlace.bar
        if bar.showsTitle != showsTitle { bar.showsTitle = showsTitle }
    }

    // MARK: - Our own scrolling

    /// The turn's first line at a third of the height.
    func show(turn: Int, isAnimated: Bool) {
        go(to: MeetingTranscriptSection.turnID(turn), anchor: UnitPoint(x: 0.5, y: 0.33), isAnimated: isAnimated)
    }

    func showRating() {
        isFollowing = false
        go(to: Self.ratingID, anchor: .center, isAnimated: false)
    }

    /// Back to the title.
    func goToRest() {
        isFollowing = false
        scroll(to: rest, isAnimated: false)
    }

    private func go(to id: String, anchor: UnitPoint, isAnimated: Bool) {
        serial += 1
        target = Target(id: id, anchor: anchor, isAnimated: isAnimated, serial: serial)
    }

    /// Where the page was before SwiftUI jumped to a target.
    private var glidesFrom: CGFloat?

    /// SwiftUI finds the target and jumps there; the way there is ours. Its own animated `scrollTo` runs a second time
    /// when the page is moved after it: Home after a click on a time came back to the turn one time in seven.
    fileprivate func glide(_ jump: () -> Void) {
        // One that still runs would be taken for the jump.
        stop()
        glidesFrom = view?.contentView.bounds.minY
        jump()
    }

    // MARK: - Scrolling by hand

    /// Where a page further is on its way to: pressed twice, it goes two pages.
    private var destination: CGFloat?

    /// A page with the focus doesn't scroll by these keys itself. False for any other key.
    func scroll(by key: KeyEquivalent) -> Bool {
        guard let view else { return false }
        let from = destination ?? view.contentView.bounds.minY
        // The lines under the bar and behind the player are not skipped.
        let page = max(40, view.contentView.bounds.height - CoverPlace.bar - MeetingPageMetrics.bottomPadding - 10)
        let wanted: CGFloat
        switch key {
        case .pageDown: wanted = from + page
        case .pageUp: wanted = place.stop(from: from, wanted: from - page)
        case .downArrow: wanted = from + 40
        case .upArrow: wanted = place.stop(from: from, wanted: from - 40)
        case .home: wanted = place.stop(from: from, wanted: 0)
        case .end: wanted = .greatestFiniteMagnitude
        default: return false
        }
        isFollowing = false
        let isPage = key == .pageDown || key == .pageUp
        scroll(to: wanted, isAnimated: isPage && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        return true
    }

    private func scroll(to offset: CGFloat, isAnimated: Bool) {
        guard let view, let document = view.documentView else { return }
        let clip = view.contentView
        let offset = min(max(0, offset), max(0, document.frame.height - clip.bounds.height))
        serial += 1
        let serial = serial
        destination = isAnimated ? offset : nil
        NSAnimationContext.runAnimationGroup { context in
            // Also stops the one before.
            context.duration = isAnimated ? 0.2 : 0
            clip.animator().setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: offset))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.serial == serial { self?.destination = nil } }
        }
        if !isAnimated {
            clip.setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: offset))
            view.reflectScrolledClipView(clip)
        }
    }

    /// Trackpad, wheel and scroller; never our own scrolling.
    private func startedByHand() {
        isFollowing = false
        stop()
    }

    private func stop() {
        if destination != nil, let clip = view?.contentView { scroll(to: clip.bounds.minY, isAnimated: false) }
    }

    // MARK: -

    fileprivate func attach(_ marker: NSView, _ part: MeetingPageMarker.Part) {
        markers[part] = Weak(view: marker)
        guard part == .page, let view = marker.enclosingScrollView, view !== self.view else { return }
        self.view = view
        view.identifier = NSUserInterfaceItemIdentifier(Self.name)
        // Of a click beside the scroller's knob.
        view.verticalPageScroll += MeetingPageMetrics.bottomPadding + CoverPlace.bar
        view.contentView.postsBoundsChangedNotifications = true
        view.contentView.postsFrameChangedNotifications = true
        // Inside the layout pass: no queue, no turn of the loop between.
        func on(_ name: Notification.Name, of object: NSView, _ run: @escaping @MainActor (MeetingPageScroll) -> Void) {
            NotificationCenter.default.publisher(for: name, object: object)
                .sink { [weak self] _ in MainActor.assumeIsolated { if let self { run(self) } } }
                .store(in: &watching)
        }
        watching = []
        on(NSScrollView.willStartLiveScrollNotification, of: view) { $0.startedByHand() }
        on(NSView.boundsDidChangeNotification, of: view.contentView) { $0.moved() }
        // A lower window changes no marker.
        on(NSView.frameDidChangeNotification, of: view.contentView) { $0.settle() }
        beforeCommit = BeforeCommit { [weak self] in self?.settleIfAsked() }
        settle()
    }
}

/// Runs in every turn of the main loop, after AppKit's layout and before CoreAnimation hands the frame over.
final class BeforeCommit {
    private let observer: CFRunLoopObserver?

    /// A higher `order` runs later.
    init(order: CFIndex = 0, _ run: @escaping @MainActor () -> Void) {
        // CoreAnimation's own observer has 2,000,000.
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000 + order) { _, _ in
            MainActor.assumeIsolated { run() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    deinit { observer.map(CFRunLoopObserverInvalidate) }
}

/// Tells `MeetingPageScroll` where a part of the page is, and when the page was laid out.
struct MeetingPageMarker: NSViewRepresentable {
    /// `picture`: the room for the cover. `top`: title, facts and state lines, with the space above them.
    enum Part { case page, picture, top, title, transcript }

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

        override func setFrameSize(_ size: NSSize) {
            let isNew = size != frame.size
            super.setFrameSize(size)
            if isNew, part != .transcript { scroll.settle() }
        }


        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
            // Here, not where the target is set: a turn whose block was drawn in the same step has no place before.
            .onChange(of: scroll.target) { _, target in
                guard let target else { return }
                let jump = { proxy.scrollTo(target.id, anchor: target.anchor) }
                if target.isAnimated && !reduceMotion { scroll.glide(jump) } else { jump() }
            }
    }
}
