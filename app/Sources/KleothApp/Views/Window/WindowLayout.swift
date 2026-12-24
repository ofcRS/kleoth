import AppKit
import KleothCore
import SwiftUI

/// The columns' widths and the `NSWindow` they are in. An object of its own: only the columns are laid out again while an
/// edge is dragged.
@MainActor final class WindowLayout: ObservableObject {
    static let shared = WindowLayout()

    /// One number, for the views that need no other.
    final class Value<Of: Equatable>: ObservableObject {
        @Published fileprivate(set) var now: Of
        fileprivate init(_ now: Of) { self.now = now }
        fileprivate func set(_ new: Of) { if now != new { now = new } }
    }

    private(set) var columns: WindowColumns
    @Published private(set) var list: CGFloat
    let showsSidebar: Value<Bool>
    /// The list's header in the toolbar.
    let header = Value<CGFloat>(280)

    private static let listKey = "dev.kleoth.window.listWidth", hiddenKey = "dev.kleoth.window.sidebarHidden"
    private static let widenedKey = "dev.kleoth.window.wasWidened"
    private let defaults = UserDefaults.standard
    /// What the user chose; a narrow window shows less.
    private var wanted: CGFloat
    private(set) weak var window: NSWindow?

    private init() {
        let columns = WindowColumns(window: WindowColumns.first.width, isHiddenByUser: defaults.bool(forKey: Self.hiddenKey))
        self.columns = columns
        wanted = defaults.object(forKey: Self.listKey) == nil ? WindowColumns.firstList : defaults.double(forKey: Self.listKey)
        list = columns.list(wanted: wanted)
        showsSidebar = Value(columns.showsSidebar)
    }

    func resized(to width: CGFloat) {
        guard width > 0 else { return }
        var columns = columns
        columns.resized(to: width)
        apply(columns)
    }

    /// The sidebar's button, ⌃⌘S and the menu.
    func set(sidebar isShown: Bool) {
        guard isShown != columns.showsSidebar else { return }
        var columns = columns
        let wider = columns.set(sidebar: isShown)
        defaults.set(columns.isHiddenByUser, forKey: Self.hiddenKey)
        apply(columns)
        guard let wider else { return }
        // Not inside SwiftUI's own update: the columns would keep their old width for good.
        DispatchQueue.main.async { [self] in
            guard let window, let screen = window.screen ?? NSScreen.main, !window.styleMask.contains(.fullScreen) else { return }
            window.setFrame(WindowColumns.frame(window.frame, width: wider, screen: screen.visibleFrame), display: true)
        }
    }

    func drag(list width: CGFloat) {
        wanted = min(max(width, WindowColumns.list.lowerBound), WindowColumns.list.upperBound)
        apply(columns)
    }

    func dragEnded() { defaults.set(Double(wanted), forKey: Self.listKey) }

    private func apply(_ new: WindowColumns) {
        columns = new
        showsSidebar.set(new.showsSidebar)
        let width = new.list(wanted: wanted)
        if list != width { list = width }
        fitHeader()
    }

    // MARK: - The header

    fileprivate(set) var headerStart: CGFloat = 0
    private var isFitting = false

    /// The header can't be wider than the list, and the toolbar decides where it begins.
    fileprivate func fitHeader() {
        guard !isFitting else { return }
        isFitting = true
        DispatchQueue.main.async { [self] in
            isFitting = false
            let width = max(60, (columns.showsSidebar ? WindowColumns.sidebar : 0) + list - headerStart - 14)
            if abs(width - header.now) > 0.5 { header.set(width) }
        }
    }

    // MARK: - The window

    fileprivate func opened(in window: NSWindow) {
        self.window = window
        // After SwiftUI gave it the saved frame.
        DispatchQueue.main.async { [self] in
            guard self.window === window, !defaults.bool(forKey: Self.widenedKey) else { return }
            defaults.set(true, forKey: Self.widenedKey)
            guard let screen = window.screen ?? NSScreen.main,
                  let frame = WindowColumns.firstFrame(window.frame, screen: screen.visibleFrame, wasWidened: false) else { return }
            window.setFrame(frame, display: true)
        }
    }
}

/// Finds the window, and keeps its title for the Window menu and VoiceOver without showing it: the header says where you are.
struct WindowHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Hook() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Hook: NSView {
        private var title: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            title = nil
            guard let window else { return }
            WindowLayout.shared.opened(in: window)
            window.titleVisibility = .hidden
            // SwiftUI shows it again with every new title. `toolbar(removing: .title)` needs macOS 15.
            title = window.observe(\.titleVisibility) { window, _ in
                MainActor.assumeIsolated { if window.titleVisibility != .hidden { window.titleVisibility = .hidden } }
            }
        }

        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Where the header begins.
struct HeaderStart: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Start() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Start: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            // The toolbar moves the item's own view, not this one.
            var above: NSView? = self
            while let view = above {
                view.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(tell), name: NSView.frameDidChangeNotification, object: view)
                above = view.superview
            }
            tell()
        }

        override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); tell() }

        @objc private func tell() {
            guard window != nil else { return }
            WindowLayout.shared.headerStart = convert(bounds, to: nil).minX
            WindowLayout.shared.fitHeader()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
