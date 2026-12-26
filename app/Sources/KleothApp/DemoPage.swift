import AppKit
import KleothCore
import SwiftUI

/// A real window for a demo's pictures and checks that nobody sees: it lies below the desktop picture, never gets a key
/// or a click of the user's, and the app is never active. Mouse and keys are handed to it directly, so a click takes the
/// way a click takes. The window server draws it, glass included: that needs the screen to be on.
@MainActor final class DemoPage {
    let window: NSWindow
    private let isMainWindow: Bool
    /// The mouse's down and up of one click have one number.
    private var clicks = 0

    init(_ content: some View, size: CGSize, appearance: NSAppearance.Name = .aqua, isMainWindow: Bool = false) {
        self.isMainWindow = isMainWindow
        let window = Window(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isRestorable = false
        window.toolbarStyle = .unified
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.appearance = NSAppearance(named: appearance)
        let host = Host(rootView: AnyView(content))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.pinned = CGRect(origin: CGPoint(x: 60, y: 60), size: size)
        window.orderBack(nil)
        self.window = window
    }

    /// A window that is there already.
    init(over window: NSWindow) {
        self.window = window
        isMainWindow = true
    }

    /// The window keeps its frame whatever its content asks for: only this changes it. Laid out before it returns.
    func resize(to size: CGSize) {
        if let window = window as? Window { window.pinned?.size = size } else { window.setFrame(CGRect(origin: window.frame.origin, size: size), display: true) }
        CATransaction.flush()
    }

    /// Of the app's window.
    func toggleSidebar() async {
        func split(_ view: NSView) -> NSSplitView? { view as? NSSplitView ?? view.subviews.lazy.compactMap(split).first }
        (window.contentView.flatMap(split)?.delegate as? NSSplitViewController)?.toggleSidebar(nil)
        try? await Task.sleep(for: .seconds(0.8))
    }

    func close() {
        window.contentView = nil
        window.orderOut(nil)
    }

    // MARK: - What it shows

    func capture() -> CGImage? { DemoDirector.picture(of: window) }

    /// Glass takes the colour of what is under it within about 1 s, but only in a window that is being drawn. Nobody sees
    /// this one: mostly a capture is enough to draw it.
    func settleGlass() async {
        for _ in 0..<25 {
            _ = capture()
            try? await Task.sleep(for: .seconds(0.05))
        }
    }

    /// The lines read off the window, with their place in it: the meeting page's, or all of them.
    func lines(all: Bool = false) -> [(text: String, frame: CGRect)] {
        guard let image = capture() else { return [] }
        let size = window.frame.size, page = MeetingPageModel.shown?.scroll.width ?? size.width
        return DemoDirector.recognizeLines(in: image)
            .filter { all || !isMainWindow || $0.1.minX * size.width > size.width - page - 4 }
            .map { ($0.0, CGRect(x: $0.1.minX * size.width, y: $0.1.minY * size.height,
                                 width: $0.1.width * size.width, height: $0.1.height * size.height)) }
    }

    /// The largest line with these words: a title stands in the toolbar too.
    func find(_ words: String, all: Bool = false) -> CGPoint? {
        lines(all: all).filter { $0.text.contains(words) }.max { $0.frame.height < $1.frame.height }
            .map { CGPoint(x: $0.frame.minX + min(14, $0.frame.width / 2), y: $0.frame.midY) }
    }

    /// Waits up to 3 s for the words: a window nobody sees can be drawn some time after it scrolled.
    func shows(_ words: String) async -> Bool {
        for _ in 0..<15 {
            if find(words) != nil { return true }
            try? await Task.sleep(for: .seconds(0.2))
        }
        return false
    }

    /// The meeting page's own scroll view, never another one.
    var scroll: NSScrollView? { DemoDirector.meetingScrollView(in: window) }

    /// 0 is the top of the whole picture, or of a page without one.
    var offset: CGFloat? { scroll?.contentView.bounds.minY }

    func scroll(to offset: CGFloat) {
        guard let scroll, let document = scroll.documentView else { return }
        let end = document.frame.height - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, min(end, offset))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Again while the page still grows: a block drawn last has its height a moment later.
    func scrollToEnd() async {
        for _ in 0..<20 {
            let before = offset
            scroll(to: .greatestFiniteMagnitude)
            try? await Task.sleep(for: .seconds(0.3))
            if offset == before { return }
        }
    }

    // MARK: - Mouse and keys

    func click(_ point: CGPoint, _ modifiers: NSEvent.ModifierFlags = []) async {
        // Where the views are drawn is where they take a click: not yet right after a scroll.
        CATransaction.flush()
        _ = capture()
        clicks += 1
        // The app isn't active, and a view may swallow the click that would activate it.
        if let hit = window.contentView?.superview?.hitTest(point) {
            let yes: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
            class_replaceMethod(type(of: hit), #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(yes), "B@:@")
        }
        // A control waits for the mouse to go up inside its own loop: it has to be in the queue before.
        NSApp.postEvent(mouse(.leftMouseUp, point, modifiers), atStart: false)
        window.sendEvent(mouse(.leftMouseDown, point, modifiers))
        while let event = NSApp.nextEvent(matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 0.03), inMode: .default, dequeue: true) {
            window.sendEvent(event)
        }
        try? await Task.sleep(for: .seconds(0.4))
    }

    /// False when the words aren't on screen.
    func click(on words: String, all: Bool = false) async -> Bool {
        guard let point = find(words, all: all) else { return false }
        await click(point)
        return true
    }

    /// The names in a row's menu, which is not opened: it would be on the user's screen.
    func menu(ofRow row: Int) async -> [String] {
        guard let table, let point = await point(inRow: row) else { return [] }
        return table.menu(for: mouse(.rightMouseDown, point))?.items.map(\.title).filter { !$0.isEmpty } ?? []
    }

    /// Of the list, near its left edge and top. Rows get their heights as they are drawn: the place is asked for until it stays.
    func point(inRow row: Int, x: CGFloat = 40) async -> CGPoint? {
        // Not half under the header that stands over the list.
        if let table, row > 0, row < table.numberOfRows, table.rect(ofRow: row).minY < table.visibleRect.minY + 80 { table.scrollRowToVisible(row - 1) }
        for _ in 0..<20 {
            guard let table, row >= 0, row < table.numberOfRows else { return nil }
            let was = table.convert(table.rect(ofRow: row), to: nil)
            _ = capture()
            try? await Task.sleep(for: .seconds(0.05))
            if table === self.table, table.convert(table.rect(ofRow: row), to: nil) == was { break }
        }
        guard let table, row >= 0, row < table.numberOfRows else { return nil }
        let frame = table.rect(ofRow: row)
        return table.convert(CGPoint(x: frame.minX + x, y: table.isFlipped ? frame.minY + 16 : frame.maxY - 16), to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: clicks, clickCount: 1, pressure: 1)!
    }

    struct Key {
        var characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []

        static let space = Key(characters: " ", code: 49), escape = Key(characters: "\u{1b}", code: 53), enter = Key(characters: "\r", code: 36)
        static let delete = Key(characters: "\u{7f}", code: 51)
        static let home = scroll(NSHomeFunctionKey, 115), end = scroll(NSEndFunctionKey, 119)
        static let pageDown = scroll(NSPageDownFunctionKey, 121), pageUp = scroll(NSPageUpFunctionKey, 116)
        static let down = scroll(NSDownArrowFunctionKey, 125), up = scroll(NSUpArrowFunctionKey, 126)
        static let nextTime = Key(characters: String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, modifiers: [.option, .function, .numericPad])
        static let copySummary = Key(characters: "C", code: 8, modifiers: [.command, .shift])

        private static func scroll(_ key: Int, _ code: UInt16) -> Key {
            Key(characters: String(UnicodeScalar(key)!), code: code, modifiers: [.function, .numericPad])
        }
    }

    func press(_ key: Key, wait: Double = 0.3) async {
        let isCommand = key.modifiers.contains(.command)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: key.modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: isCommand ? key.characters.lowercased() : key.characters,
                charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)!
            if type == .keyDown, isCommand, window.performKeyEquivalent(with: event) { break }
            window.sendEvent(event)
        }
        try? await Task.sleep(for: .seconds(wait))
    }

    /// What Copy in the Edit menu does: ⌘C goes to the menu, and that looks for the key window, which this one never is.
    func copy() async {
        _ = window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil)
        try? await Task.sleep(for: .seconds(0.3))
    }

    /// Three lines of the wheel over the page.
    func turnWheel(wait: Double = 0.4) async {
        send(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0)!)
        try? await Task.sleep(for: .seconds(wait))
    }

    /// Two fingers on the trackpad, 12 pt a step, without a throw. Down the page when `distance` is more than 0.
    func swipe(_ distance: CGFloat) async {
        func step(_ points: Int32, phase: Int64) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            send(event)
        }
        step(0, phase: 1)    // began
        for _ in 0..<Int(abs(distance) / 12) {
            step(distance > 0 ? -12 : 12, phase: 2)
            try? await Task.sleep(for: .seconds(0.012))
        }
        // AppKit drops a step that is still waiting when the fingers lift, with or without our code.
        try? await Task.sleep(for: .seconds(0.06))
        step(0, phase: 4)    // ended
        try? await Task.sleep(for: .seconds(0.1))
    }

    private func send(_ event: CGEvent) {
        let point = window.convertPoint(toScreen: CGPoint(x: window.frame.width * 0.65, y: window.frame.height / 2))
        event.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
        for field in [CGEventField.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            event.setIntegerValueField(field, value: Int64(window.windowNumber))
        }
        window.sendEvent(NSEvent(cgEvent: event)!)
    }

    // MARK: -

    /// Takes keys as the window in use would, and is never the user's key window. Never a `.nonactivatingPanel`: that one gets
    /// the keyboard while another app is in front, and what the user typed there came here.
    private final class Window: NSPanel {
        /// The hosting view would change it.
        var pinned: CGRect? { didSet { if let pinned { super.setFrame(pinned, display: true) } } }

        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func setFrame(_ frame: NSRect, display: Bool) { super.setFrame(pinned ?? frame, display: display) }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
        @objc(hasKeyAppearance) var demoHasKeyAppearance: Bool { true }
        @objc(hasMainAppearance) var demoHasMainAppearance: Bool { true }
        @objc(_hasActiveAppearance) func demoHasActiveAppearance() -> Bool { true }
    }

    private final class Host: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

extension MeetingPageModel {
    /// Read, and drawn to its last block.
    var isWhole: Bool {
        transcript.map { drawing.blocks >= TranscriptBlocks(turns: $0.value?.utterances.count ?? 0).count } ?? false
    }
}
