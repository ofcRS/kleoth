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

    /// How much of the transcript is above the screen, from 0 to 1. Nil: it is further down.
    var transcriptAbove: Double? {
        guard let view, let transcript = markers[.transcript]?.view, transcript.frame.height > 0 else { return nil }
        let top = transcript.convert(transcript.bounds, to: view.contentView).minY
        let above = view.contentView.bounds.minY + CoverPlace.bar - top
        return above > 0 ? min(1, above / transcript.frame.height) : nil
    }

    /// Selected words of the page: a text view that can't be edited.
    var hasSelectedWords: Bool {
        guard let text = view?.window?.firstResponder as? NSTextView else { return false }
        return !text.isEditable
    }

    // MARK: - Its place

    private var keeper = CoverPageOffset()
    /// The held text stays where it is while the blocks above it are drawn.
    private var hold: PageHold?
    private weak var heldView: NSView?
    private var heldID: String?
    /// Two can be there: a turn that is held and the text with the current match.
    private var texts: [String: Weak] = [:]
    private var heldText: NSView? { heldID.flatMap { texts[$0]?.view } }
    /// The held text is wanted on the screen, as soon as it is laid out.
    private var aim: Aim?
    /// The one the page glides to now.
    private var glide: Aim?

    private struct Aim {
        var id: String
        /// So much further: to a word in a long text.
        var down: CGFloat
        var isAnimated: Bool
        /// More is drawn above it later.
        var holds: Bool
    }
    private var isPlacing = false
    private var beforeCommit: BeforeCommit?

    /// Of the column: on macOS 26 the document also lies under the sidebar.
    var width: CGFloat { markers[.page]?.view?.frame.width ?? 0 }
    var place: CoverPlace { CoverPlace(width: width, head: head) }
    /// Where the page opens.
    var rest: CGFloat { place.rest }
    /// The held text from the screen's top. This one and the next two are for a demo's checks.
    var heldAt: CGFloat? {
        guard let view, let turn = heldText, let document = view.documentView, turn.isDescendant(of: document) else { return nil }
        return turn.convert(turn.bounds, to: document).minY - view.contentView.bounds.minY
    }
    /// It glides somewhere now. For a demo's checks.
    var isOnItsWay: Bool { destination != nil }
    /// Nil before the page is in its window.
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

    /// The page was laid out: put it where it belongs. Each part tells when it gets another size, and the last one to
    /// tell finds the others in their places.
    fileprivate func settle() {
        guard let view, width > 0, isLaidOut else { return }
        let clip = view.contentView
        if let offset = keeper.settle(at: clip.bounds.minY, shape(view), text: textY) {
            isPlacing = true
            let before = clip.bounds.minY
            clip.setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: offset))
            view.reflectScrolledClipView(clip)
            hold?.keeperMoved(by: clip.bounds.minY - before)
            isPlacing = false
            // On the way to a turn, which moved too: SwiftUI finds it again.
            if isGliding, destination != nil, let target { go(to: target.id, anchor: target.anchor, isAnimated: true) }
            if destination != nil, let glide { aim = glide }
        }
        let width = CoverPlace.barWidth(column: width, isSidebarHidden: isSidebarHidden)
        if bar.maxWidth != width {
            bar.maxWidth = width
            fitBar()
        }
        updateBar()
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
            scroll(to: to, isAnimated: true)
            isGliding = true
            return
        }
        keeper.moved(to: view.contentView.bounds.minY, shape(view), text: textY)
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

    /// The same without SwiftUI, for a text with the marker `held` behind it, or a line that is so much further down in it. SwiftUI
    /// looks for a turn that was just drawn where it isn't yet, and sets its place once more when the page goes further by itself.
    /// Scrolling meanwhile calls it off.
    func show(held id: String, down: CGFloat, isAnimated: Bool, holds: Bool) {
        endHold()
        heldID = id
        aim = Aim(id: id, down: down, isAnimated: isAnimated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, holds: holds)
    }

    func endHold() {
        hold = nil
        aim = nil
        glide = nil
    }

    /// Everything is drawn. What gets higher from now on is the reader's doing, and moves what is below it.
    func finishHold() {
        keepHeld()
        hold = nil
        aim?.holds = false
    }

    var isWaitingForTurn: Bool { aim != nil }

    /// Before each frame, when everything was laid out: a block above the text that got another height than the place it had moves the
    /// page by as much.
    private func keepHeld() {
        guard hold != nil || aim != nil, let view, let text = heldText, let document = view.documentView, text.isDescendant(of: document) else { return }
        let y = text.convert(text.bounds, to: document).minY, clip = view.contentView
        if let aim {
            guard isLaidOut else { return }
            let top = view.contentInsets.top
            scroll(to: y + aim.down - top - 0.33 * (clip.bounds.height - top), isAnimated: aim.isAnimated)
            self.aim = nil
            glide = aim.isAnimated ? aim : nil
            hold = aim.holds ? PageHold() : nil
        }
        if text !== heldView {
            heldView = text
            if hold != nil { hold = PageHold() }
        }
        guard let further = hold?.settle(turn: y), abs(further) > 0.01, destination == nil,
              // Below the screen: what moved it isn't above what is read.
              y - further < clip.bounds.maxY else { return }
        isPlacing = true
        clip.setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: min(max(0, clip.bounds.minY + further), end)))
        view.reflectScrolledClipView(clip)
        isPlacing = false
        keeper.shifted(to: clip.bounds.minY)
        updateBar()
    }

    func showRating() {
        isFollowing = false
        go(to: Self.ratingID, anchor: .center, isAnimated: false)
    }

    /// Back to the title.
    func goToRest() {
        isFollowing = false
        endHold()
        scroll(to: rest, isAnimated: false)
    }

    private func go(to id: String, anchor: UnitPoint, isAnimated: Bool) {
        endHold()
        serial += 1
        target = Target(id: id, anchor: anchor, isAnimated: isAnimated, serial: serial)
    }

    /// Where the page was before SwiftUI jumped to a target.
    private var glidesFrom: CGFloat?
    /// What runs goes to a target, not a page further.
    private var isGliding = false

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
    /// How often the reader scrolled. A match that is found after that doesn't pull them away.
    private(set) var timesByHand = 0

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
        timesByHand += 1
        endHold()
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
        isGliding = false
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
        timesByHand += 1
        aim = nil
        glide = nil
        stop()
    }

    /// Not a throw that still runs: what the reader did after it counts.
    private func goesOnByHand() {
        guard !isPlacing, NSApp.currentEvent.map({ $0.type != .scrollWheel || $0.momentumPhase.isEmpty }) ?? true else { return }
        startedByHand()
    }

    fileprivate func stop() {
        if destination != nil, let clip = view?.contentView { scroll(to: clip.bounds.minY, isAnimated: false) }
    }

    // MARK: -

    fileprivate func attach(_ marker: NSView, _ part: MeetingPageMarker.Part, _ id: String?) {
        if let id {
            texts = texts.filter { $0.value.view != nil }
            texts[id] = Weak(view: marker)
        }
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
        // Quick notches of an ordinary wheel are one start: the further ones only tell this.
        on(NSScrollView.didLiveScrollNotification, of: view) { $0.goesOnByHand() }
        on(NSView.boundsDidChangeNotification, of: view.contentView) { $0.moved() }
        // A lower window changes no marker.
        on(NSView.frameDidChangeNotification, of: view.contentView) { $0.settle() }
        beforeCommit = BeforeCommit { [weak self] in
            // A jump to where the page already is moves nothing.
            self?.glidesFrom = nil
            self?.keepHeld()
        }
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
    enum Part { case page, picture, top, title, transcript, held }

    let part: Part
    let scroll: MeetingPageScroll
    /// Of the held text.
    var id: String?

    func makeNSView(context: Context) -> NSView { Marker(part, scroll, id) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        private let part: Part
        private let scroll: MeetingPageScroll
        private let id: String?

        init(_ part: Part, _ scroll: MeetingPageScroll, _ id: String?) {
            self.part = part
            self.scroll = scroll
            self.id = id
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { scroll.attach(self, part, id) }
        }

        override func setFrameSize(_ size: NSSize) {
            let isNew = size != frame.size
            super.setFrameSize(size)
            if isNew, part != .transcript, part != .held { scroll.settle() }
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
                if target.isAnimated && !reduceMotion {
                    scroll.glide(jump)
                } else {
                    // One that still runs would bring the page back to its turn with the next change of height above.
                    scroll.stop()
                    jump()
                }
            }
    }
}
