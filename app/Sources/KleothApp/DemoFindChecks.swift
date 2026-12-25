import AppKit
import KleothCore
import SwiftUI

/// The `find` script. First the panel over the app's own SwiftUI `Window`: only there the toolbar is the system's. Then the same
/// in a `DemoPage`, with more to find, and the pictures.
extension DemoDirector {
    func findScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let board = ownClipboard() else { return }
        defer { board.releaseGlobally() }
        recording.userName = "Wren"
        let codex = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        recording.showInDemo(providerStatus: codex)
        await panelOverTheWindow()
    }

    // MARK: - Over the app's own window

    private func panelOverTheWindow() async {
        let panel = FindPanel.shared
        DemoWindowApp.open?()
        for _ in 0..<60 where DemoWindowApp.window == nil { await hold(0.05) }
        guard let window = DemoWindowApp.window else { return failures.append("no window") }
        let page = DemoPage(over: window)
        await soon("the list has the keys", within: 6) { page.table != nil && window.firstResponder === page.table }
        await page.settleGlass()
        for usesChild in [false, true] {
            let how = usesChild ? "in a window over it" : "in it"
            FindPanel.usesChildWindow = usesChild
            check(menuKey("k"), "\(how): ⌘K is in the menu")
            await hold(0.4)
            check(panel.isOpen && (panel.child != nil) == usesChild, "\(how): the panel is there")
            let over = panel.child.map { DemoPage(over: $0) } ?? page
            check(hasField(over.window), "\(how): its field has the keys (\(String(describing: over.window.firstResponder)))")
            for point in [CGPoint(x: 20, y: window.frame.height - 20), CGPoint(x: window.frame.width - 60, y: window.frame.height - 26), CGPoint(x: 40, y: 40)] {
                let hit = over.window.contentView?.superview?.hitTest(point)
                check(hit.map(isPanel) ?? false, "\(how): it lies over \(point) (\(hit.map { "\(type(of: $0))" } ?? "nothing"))")
            }
            for letter in "lens" { await over.press(.init(characters: String(letter), code: 0), wait: 0.05) }
            check(panel.text == "lens", "\(how): typed letters arrive (\(panel.text))")
            await soon("\(how): it finds", within: 10) { panel.state.rows.contains { $0.group == .said || $0.group == .written } }
            let first = panel.state.chosen
            await over.press(.down)
            check(first != nil && panel.state.chosen != first, "\(how): ↓ goes on")
            await over.press(.up)
            check(panel.state.chosen == first, "\(how): ↑ goes back")
            await page.settleGlass()
            add(page, "real window, \(how)")
            if usesChild { add(over, "the window over it") }
            await over.press(.escape)
            check(!panel.isOpen && window.isVisible, "\(how): Escape closes it, and nothing else")
            await soon("\(how): the list has the keys again") { window.firstResponder === page.table }
            _ = menuKey("k")
            await hold(0.3)
            check(panel.text == "lens" && !panel.state.rows.isEmpty, "\(how): the words are still there")
            await (panel.child.map { DemoPage(over: $0) } ?? page).click(CGPoint(x: window.frame.width - 60, y: window.frame.height - 26))
            check(!panel.isOpen, "\(how): a click on the dimmed toolbar closes it")
            panel.type("")
        }
        FindPanel.usesChildWindow = false
        window.close()
        await soon("closed") { !MainWindow.shared.isOpen }
    }

    /// As the key takes it: the app's menu first.
    private func menuKey(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }

    private func hasField(_ window: NSWindow) -> Bool { (window.firstResponder as? NSTextView)?.delegate is FindField.Field }

    private func isPanel(_ view: NSView) -> Bool { view is NSHostingView<FindPanelView> || view.superview.map(isPanel) ?? false }
}
