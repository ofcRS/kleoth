import AppKit
import KleothCore
import SwiftUI

/// Settings' real sheets, on its real window out of sight: what no picture and
/// no core test can show. Part of the `settings` script.
extension DemoDirector {
    /// `show`: everything on, or everything off. `inApp`: with what the Settings scene injects.
    func checkSheets(show: (Bool) -> Void, inApp: (SettingsView) -> AnyView) async {
        let routing = SettingsRouting.shared
        func failed(_ message: String) {
            Self.report("settings failed: \(message)")
            exit(1)
        }
        func wait(for met: () -> Bool) async -> Bool {
            for _ in 0..<400 where !met() { try? await Task.sleep(for: .milliseconds(10)) }
            return met()
        }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func openPage(_ page: SettingsPage) { UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.storageKey) }
        func openWindow() -> NSWindow {
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 780, height: 560), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = NSHostingView(rootView: inApp(SettingsView(height: 560)))
            window.orderBack(nil)
            return window
        }
        func isUp(in window: NSWindow) async -> Bool {
            let isUp = await wait(for: { window.attachedSheet != nil })
            window.attachedSheet?.alphaValue = 0
            return isUp
        }
        func open(_ sheet: some View, _ name: String) async -> NSWindow {
            let window = openWindow()
            routing.open(sheet)
            if await !isUp(in: window) { failed("the \(name) sheet did not open") }
            return window
        }
        func press(_ key: String, in window: NSWindow) {
            guard let sheet = window.attachedSheet, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53) else { return }
            _ = sheet.performKeyEquivalent(with: event)
        }
        /// Closed, and nothing comes up afterwards.
        func expectClosed(_ window: NSWindow, _ name: String) async {
            if await !wait(for: { window.attachedSheet == nil && !routing.sheetIsOpen }) { failed("\(name): the sheet stays") }
            await pause(150)
            if window.attachedSheet != nil { failed("\(name): the sheet comes up after all") }
            window.close()
            window.contentView = nil
        }

        let sheets: [(name: String, view: AnyView)] = [
            ("agent", AnyView(AgentSheet(.checkThat, turningOn: true))), ("automation's agent", AnyView(AgentSheet(.automation, turningOn: true))),
            ("webhook", AnyView(WebhookSheet(turningOn: true))), ("command", AnyView(CommandSheet(turningOn: true))),
            ("prompt", AnyView(PromptSheet(turningOn: true))), ("key", AnyView(ElevenLabsKeySheet(turnOn: { _ in }))),
            ("spellings", AnyView(SpellingsSheet(text: .constant(""), readers: []))),
            ("personal context", AnyView(PersonalContextPreviewSheet(block: nil))),
        ]

        // Every way a sheet can end, this many milliseconds after the click:
        // before it is there, while it comes down, and once it stands.
        let ways = ["Esc", "closed", "window closed", "window closed and opened again", "page asked for", "page chosen", "settings changed", "settings unreadable",
                    "another sheet", "another sheet while it closes"]
        var turn = 0
        for way in ways {
            for delay in [0, 10, 30, 60, 120, 250, 700] {
                let (name, sheet) = sheets[turn % sheets.count]
                turn += 1
                let what = "\(name), \(way) after \(delay) ms"
                show(turn % 2 == 0)
                openPage(.automations)
                let window = openWindow()
                await pause(50)
                routing.open(sheet)
                let id = routing.sheet?.id
                if !routing.sheetIsOpen { failed("\(what): a page request would not wait") }
                if way == "Esc", await !isUp(in: window) { failed("\(what): the sheet did not open") }
                await pause(delay)
                window.attachedSheet?.alphaValue = 0
                if let up = window.attachedSheet, up.preventsApplicationTerminationWhenModal { failed("\(what): the sheet keeps Kleoth from quitting") }

                switch way {
                case "Esc":
                    press("\u{1b}", in: window)
                case "window closed":
                    window.close()
                case "window closed and opened again":
                    window.close()
                    window.orderBack(nil)
                case "page asked for":
                    routing.go(to: .general)
                    await pause(100)
                    if UserDefaults.standard.string(forKey: SettingsPage.storageKey) != SettingsPage.automations.rawValue {
                        failed("\(what): the page changed under the sheet")
                    }
                    routing.sheet = nil
                    if await !wait(for: { UserDefaults.standard.string(forKey: SettingsPage.storageKey) == SettingsPage.general.rawValue }) {
                        failed("\(what): the page never came")
                    }
                case "page chosen":
                    openPage(.permissions)
                    await pause(300)
                    if window.attachedSheet == nil || routing.sheet?.id != id { failed("\(what): the sheet went with the page") }
                    routing.sheet = nil
                case "settings changed":
                    show(turn % 2 != 0)
                    await pause(100)
                    routing.sheet = nil
                case "settings unreadable":
                    SettingsAccess.shared.showInDemo(.unavailable(status: -128))
                    await pause(300)
                    if window.attachedSheet == nil || routing.sheet?.id != id { failed("\(what): the sheet went with the form") }
                    routing.sheet = nil
                    SettingsAccess.shared.showInDemo(.available)
                case "another sheet", "another sheet while it closes":
                    routing.open(WebhookSheet(turningOn: true))
                    if routing.sheet?.id != id { failed("\(what): it replaced the first") }
                    routing.sheet = nil
                    if way != "another sheet" { await pause(delay) }
                    var isShown = false
                    routing.open(PromptSheet(turningOn: true).onAppear { isShown = true })
                    if await !wait(for: { isShown && window.attachedSheet != nil }) { failed("\(what): the second did not open") }
                    window.attachedSheet?.alphaValue = 0
                    await pause(50)
                    routing.sheet = nil
                default:
                    routing.sheet = nil
                }
                await expectClosed(window, what)
            }
        }
        show(false)
        openPage(.automations)

        // A preview asked for right before the window closes stays away.
        for closes in [false, true] {
            let window = openWindow()
            await pause(50)
            SettingsPersonalContextRows.showPreview(outputDir: DemoMode.outputDir)
            if closes { window.close() }
            if await wait(for: { routing.sheetIsOpen }) == closes { failed(closes ? "the preview waits for the next opening" : "no preview") }
            routing.sheet = nil
            await expectClosed(window, "the preview")
        }

        // The buttons: Esc is Cancel, Return is Save or Turn On.
        let stored = WebhookDraft(AfterMeetingSettings(webhookURL: "https://hooks.example.test/a", webhookSecret: "invented"))
        let new = "https://hooks.example.test/b"
        let change = [SettingsChange(key: AfterMeetingSettings.Key.webhookURL, value: new)]
        let cases: [(name: String, turningOn: Bool, url: String?, key: String, writes: [SettingsChange]?, closes: Bool)] = [
            ("Cancel after typing", false, new, "\u{1b}", nil, true),
            ("Cancel instead of Turn On", true, new, "\u{1b}", nil, true),
            ("Save", false, new, "\r", change, true),
            ("Save without a change", false, nil, "\r", nil, true),
            ("Turn On with what is stored", true, nil, "\r", [], true),
            ("Turn On after typing", true, new, "\r", change, true),
            ("Turn On with a problem", true, "http://hooks.example.test/b", "\r", nil, false),
        ]
        for test in cases {
            var state = SettingsSheetState(stored, turningOn: test.turningOn)
            if let url = test.url { state.draft.url = url }
            var written: [SettingsChange]?
            let window = await open(WebhookForm(state: state) { written = $0 }, test.name)
            press(test.key, in: window)
            await pause(300)
            if routing.sheetIsOpen == test.closes { failed("\(test.name): the sheet \(test.closes ? "stays open" : "closed")") }
            if written != test.writes { failed("\(test.name): it did not write what it should") }
            routing.sheet = nil
            await expectClosed(window, test.name)
        }
        for (key, expected) in [("\u{1b}", nil), ("\r", "invented")] as [(String, String?)] {
            var given: String?
            let window = await open(ElevenLabsKeySheet(key: " invented\n") { given = $0 }, "key")
            press(key, in: window)
            await expectClosed(window, "key")
            if given != expected { failed("the key sheet gave the wrong key") }
        }

        // The list: opening it writes nothing, here over a file that can't be read.
        let file = DemoMode.outputDir.appendingPathComponent("dictionary.json")
        let before = try? Data(contentsOf: file)
        let unreadable = Data("not a list".utf8)
        try? unreadable.write(to: file)
        let list = TypedText()
        let window = await open(SpellingsList(list: list), "spellings")
        list.text = "Loaded late"
        await pause(1_000)
        if (try? Data(contentsOf: file)) != unreadable { failed("the list was written without typing") }
        guard let editor = window.attachedSheet?.contentView.flatMap(Self.textView) else { return failed("the list has no editor") }
        editor.insertText("Northwind", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        press("\u{1b}", in: window)
        if AppConfig.dictionaryStore.load() != ["Northwind"] { failed("Done did not save the list") }
        await expectClosed(window, "spellings")
        try? FileManager.default.removeItem(at: file)
        try? before?.write(to: file)
    }

    private static func textView(in view: NSView) -> NSTextView? {
        view as? NSTextView ?? view.subviews.lazy.compactMap(textView).first
    }
}

/// Stands in for the text a page holds.
@MainActor
private final class TypedText: ObservableObject {
    @Published var text = ""
}

private struct SpellingsList: View {
    @ObservedObject var list: TypedText

    var body: some View { SpellingsSheet(text: $list.text, readers: []) }
}
