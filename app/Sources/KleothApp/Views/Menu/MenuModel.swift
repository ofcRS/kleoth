import AppKit
import KleothCore
import SwiftUI

/// What the menu bar window knows beside the controllers. It lives as long as the app: ✕ holds until Kleoth quits.
@MainActor final class MenuModel: ObservableObject {
    static let shared = MenuModel()

    @Published private(set) var closed: Set<MenuNotice> = []
    /// The newest one, read when the window opens.
    @Published private(set) var dictation: DictationLogEntry?
    /// Open tasks of the user, by folder path, for the meetings that are shown.
    @Published private(set) var tasks: [String: Int] = [:]
    /// Closed, its content is kept and its clocks would go on.
    @Published private(set) var isOpen = false
    @Published private(set) var demo: MenuNotices.Source?
    weak var window: NSWindow?

    private let reader = MeetingListFacts()
    private var isStarting = false
    private var stopped: ContinuousClock.Instant?

    private init() {}

    func close(_ notice: MenuNotice) { closed.insert(notice) }

    func menuClosed() { isOpen = false }

    func opened(_ dictation: DictationController) {
        isOpen = true
        Task {
            let last = await dictation.readLastDictation()
            if last != self.dictation { self.dictation = last }
        }
    }

    func readTasks(_ folders: [URL], userName: String) async {
        let read = await reader.read(folders, userName: userName).mapValues(\.openTasksForYou)
        if !Task.isCancelled, read != tasks { tasks = read }
    }

    /// With a meeting and the screen recorded together, the other Stop comes to the same place: the second click doesn't count there either.
    func stop(_ stop: () -> Void) {
        guard takesStart else { return }
        stopped = .now
        if DemoMode.isOn { demoStops += 1 }
        stop()
    }

    /// Not right after Stop (`AfterStop`). Only the menu's own starts ask.
    var takesStart: Bool { AfterStop.startCounts(sinceStop: stopped.map { $0.duration(to: .now) / .seconds(1) }) }

    func start(_ start: () -> Void) {
        guard takesStart else { return }
        if DemoMode.isOn { demoStarts.append(window?.isVisible ?? false) } else { start() }
    }

    /// The words go to the app that was in front, so this waits until our window is gone and that app is back (`EarlierApp`).
    func dictate(_ dictation: DictationController) {
        guard !isStarting else { return }
        isStarting = true
        Task {
            let since = ContinuousClock.now
            while !EarlierApp.isReady(
                menuIsOpen: window?.isVisible ?? false,
                kleothIsInFront: NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
                waited: since.duration(to: .now) / .seconds(1)) {
                try? await Task.sleep(for: .seconds(EarlierApp.step))
            }
            isStarting = false
            if DemoMode.isOn { demoStarts.append(window?.isVisible ?? false) } else { dictation.startHandsFreeFromPill() }
        }
    }

    /// Only for a demo's pictures.
    func showInDemo(_ source: MenuNotices.Source) {
        guard DemoMode.isOn else { return }
        demo = source
        closed = []
    }
    /// One for each start that a demo launch leaves out: whether the menu was still open.
    private(set) var demoStarts: [Bool] = []
    private(set) var demoStops = 0
}

/// Tells the model which window the menu is in.
struct MenuWindowHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Hook() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Hook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MenuModel.shared.window = window }
        }
        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
