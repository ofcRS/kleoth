import AppKit
import CoreText
import ImageIO
import KleothCore
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// Films the README's meeting and recordings-viewer demos from a `-KleothDemo`
/// launch (design: `docs/plans/2026-09-24-demo-mode.md` §2).
///
/// The window, the meeting view and the viewer are internal to this
/// executable, so the film comes from the app itself: the director builds its
/// own window (the SwiftUI `Window` scenes open only from the menu-bar
/// label, which a demo launch doesn't have), orders it behind every other
/// window without activating, drives it through the hooks the app
/// has, and captures that one window 20 times a second — capturing your own
/// window needs no permission. Each frame is set on the part-1 stage with a
/// caption (`pillsandbox/Demo.swift`), written as a PNG with an ffmpeg concat
/// list, and the app quits. `app/branding-src/demo/make-app-demos.sh` runs it.
@MainActor
final class DemoDirector {
    enum Script: String {
        /// A meeting: summary → tasks → what each person said → the next meeting.
        case meeting
        /// A screen recording playing, its words highlighting as they're said.
        case viewer
        /// The README's pictures: a meeting's page, a running call's and the menu bar window, light then dark, without a desktop
        /// behind them. Out of sight.
        case still
        /// The covers hero: the newest meeting with a cover at three scroll
        /// offsets, light then dark, then a meeting without one. Verification
        /// frames, not a README film.
        case cover
        /// The rating row in each of its states, the page it sits on, and
        /// Settings' Covers section per engine, light then dark. Drawn straight
        /// into images: no window is ever on screen. Verification frames.
        case rating
        /// One picture per state a meeting can be in, then the menu,
        /// Settings, the welcome steps and the notices, light then dark. Drawn
        /// like `rating`, from what `make-pages-data.ts` writes.
        case pages
        /// The meeting page used: ticks, playing and following, keys, a new
        /// title, reloading, quick switching, the names sheet. Checks, on the
        /// real window, out of sight (`DemoPageChecks.swift`).
        case page
        /// Every Settings page, whole, with everything off, on, lacking what it
        /// needs, and with a local server here or elsewhere; then the states of
        /// the window itself. Drawn like `rating` (`DemoSettingsPictures.swift`).
        case settings
        /// The window used: widths, sidebar, links, selection, filter,
        /// dictations, titles typed in the list, several at once. Checks and
        /// pictures, out of sight (`DemoWindowChecks.swift`).
        case window
        /// Find used: the panel, its keys, what it finds, Show All, ⌘F on a page, then the pictures. Out of
        /// sight (`DemoFindChecks.swift`).
        case find
        /// The menu bar window in a real `MenuBarExtra`, and its icon. Out of sight (`DemoMenuChecks.swift`).
        case menu
        /// The page of a running call in the window, with a made-up recorder. Out of sight (`DemoCallChecks.swift`).
        case call
        /// The packaged-app smoke test (`app/smoke-test.sh`): the window's three
        /// lists with a meeting open, then Settings' eight pages, one captioned
        /// still each. Exits 1 on a failed check; a crash fails it too.
        case smoke
    }

    /// Words from the smoke fixture meeting's TL;DR
    /// (`app/smoke/fixture/meeting-2026-01-05-100000/summary.json`): read off
    /// the meeting page, they prove the page drew the meeting.
    static let smokeFixturePhrase = "Lighthouse relaunch"

    /// The file `make-demo-data.ts` leaves in every folder it makes, and that
    /// hand-made fictional fixtures (the covers-hero ones) carry too. A folder
    /// without it — the real `~/Kleoth`, or wherever Settings points — is never
    /// filmed: its meetings would end up in a public README.
    static let folderMarker = ".kleoth-demo"

    private static var current: DemoDirector?
    private static var appDelegate: DemoAppDelegate?

    /// `KleothMain` in demo mode: a plain AppKit app — no scenes, no
    /// `AppDelegate` — whose only job is `start()`. Only the `window` script
    /// has the app's window as a scene, and still nothing else of the app.
    static func launch() {
        if DemoMode.script == Script.window.rawValue {
            prepare()
            DemoWindowApp.prepare()
            return DemoWindowApp.main()
        }
        if DemoMode.script == Script.menu.rawValue {
            prepare()
            DemoWindowApp.prepare()
            DemoMenuApp.prepare()
            return DemoMenuApp.main()
        }
        let app = NSApplication.shared
        let delegate = DemoAppDelegate()
        appDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    static func start() {
        prepare()
        guard let current, let (recording, dictation, screen) = current.controllers else { return }
        current.begin(recording: recording, dictation: dictation, screen: screen)
    }

    /// The app's window with what the app gives it.
    static func appWindow() -> some View { inApp(MainWindowView()) }

    static func inApp(_ view: some View) -> some View {
        let director = current!, (recording, dictation, screen) = director.controllers!
        return view
            .environmentObject(recording).environmentObject(dictation).environmentObject(screen).environmentObject(director.covers!)
            .environmentObject(AfterMeetingController.sharedInstance()).environmentObject(LiveCheckController.sharedInstance())
            .environmentObject(UpdaterController.sharedInstance())
    }

    private static func prepare() {
        guard current == nil else { return }
        // The copy make-app-demos.sh assembles, with its own defaults, saved
        // state and privacy grants — never the installed app, never a bare binary.
        guard Bundle.main.bundleIdentifier?.hasPrefix("dev.kleoth.demo.") == true else {
            return quit("-KleothDemo runs only as dev.kleoth.demo.<run> — use app/branding-src/demo/make-app-demos.sh")
        }
        guard let folder = DemoMode.folder,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(folderMarker).path) else {
            return quit("-KleothDemo needs a folder made by make-demo-data.ts (with \(folderMarker))")
        }
        guard let film = DemoMode.filmDirectory else {
            return quit("-KleothDemoFilm needs an absolute folder")
        }
        guard let script = DemoMode.script.flatMap(Script.init(rawValue:)) else {
            return quit("-KleothDemoScript must be meeting, viewer, still, cover, rating, pages, page, settings, window, find, menu or smoke")
        }
        // The controllers the window reads, built here (each sets its `shared`):
        // in demo mode no `KleothApp` exists to own them. Covers stay Off
        // (`AppConfig.settings()` forces it), so nothing is drawn;
        // `showsCovers` shows the folder's own pictures, which the `cover`
        // script films.
        let recording = RecordingController()
        let dictation = DictationController()
        let screen = ScreenRecordingController()
        let director = DemoDirector(script: script, film: film)
        director.controllers = (recording, dictation, screen)
        director.covers = CoverController()
        current = director
        leaveTheUsersKeys()
    }

    /// A script hands its keys to its window itself, so one that comes from macOS was typed by the user, for another app.
    /// Then the run ends at once, and the key is not looked at.
    private static func leaveTheUsersKeys() {
        // AppKit asks to be in front before it shows an alert, and sometimes macOS lets it.
        for name in ["activateIgnoringOtherApps:", "activate"] {
            guard let method = class_getInstanceMethod(NSApplication.self, Selector((name))) else { continue }
            let stay: @convention(block) (NSApplication) -> Void = { _ in }
            method_setImplementation(method, imp_implementationWithBlock(stay))
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { _ in
            MainActor.assumeIsolated { quit("the user's keys came here") }
            return nil
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { quit("the app came to the front") }
        }
    }

    /// Every run that does not end with its film exits 1.
    private static func quit(_ message: String) {
        report("\(DemoMode.script ?? "the script") failed: \(message)")
        exit(1)
    }

    nonisolated static func report(_ message: String) {
        FileHandle.standardError.write(Data("demo: \(message)\n".utf8))
    }

    // MARK: - State

    private let script: Script
    private let writer: DemoFilmWriter
    private var controllers: (RecordingController, DictationController, ScreenRecordingController)?
    private(set) var covers: CoverController?
    private var window: NSWindow?
    private var captureTimer: Timer?
    private var started = Date()
    private var caption = ""
    /// What went wrong: any entry makes the run exit 1.
    var failures: [String] = []
    /// What had to be seen once and wasn't: any entry makes the run exit 3, not passed.
    var incomplete: [String] = []
    /// What a locked screen doesn't let us see, or a busy Mac measure. Before a release one run without any.
    private var notChecked = 0
    /// Of the last minute, if more wanted to run than the Mac has cores.
    static var tooMuchLoad: Double? {
        var load = [0.0]
        guard getloadavg(&load, 1) == 1, load[0] > Double(ProcessInfo.processInfo.activeProcessorCount) else { return nil }
        return load[0]
    }
    static var isDisplayAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    static var isScreenLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
    func skip(_ what: String, because reason: String = "the screen is locked") {
        notChecked += 1
        Self.report("not checked, \(reason): \(what)")
    }
    /// Pictures handed to the writer by `still`.
    private(set) var pictures = 0
    /// Keeps App Nap from throttling the capture timer: this app has no
    /// visible front window and is never active.
    private var activity: NSObjectProtocol?

    private init(script: Script, film: URL) {
        self.script = script
        // The cover and smoke frames are stills too (Retina); their captions name each one.
        writer = DemoFilmWriter(directory: film, stage: script == .meeting || script == .viewer ? .film : script == .still ? .bare : .still)
    }

    private var windowSize: CGSize {
        switch script {
        case .meeting, .smoke: return CGSize(width: 1180, height: 780)
        case .still: return CGSize(width: 1060, height: 720)
        // Wide enough for the viewer's side-by-side layout (video left,
        // transcript right), which starts at a 760 pt detail pane.
        case .viewer: return CGSize(width: 1320, height: 680)
        case .cover, .rating, .pages, .page, .settings, .window, .find, .menu, .call: return CGSize(width: 700, height: 760)   // the meeting page alone
        }
    }

    // MARK: - Run

    private func begin(recording: RecordingController, dictation: DictationController, screen: ScreenRecordingController) {
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Filming a README demo")
        // The whole run is a few minutes at most; never leave a demo
        // instance behind.
        Task { @MainActor in
            // `page` waits up to 80 s for the glass at each of six places.
            let limit = script == .page ? 900 : [.settings, .pages, .cover, .window, .find, .menu, .call].contains(script) ? 600 : 150
            try? await Task.sleep(for: .seconds(limit))
            Self.quit("timed out")
        }
        Task { @MainActor in
            if [.still, .cover, .rating, .pages, .page, .settings, .window, .find, .menu, .call].contains(script) {
                try? await Task.sleep(for: .seconds(1))   // the meeting list loads
                switch script {
                case .pages: await pagesScript(recording, dictation, screen)
                case .page: await pageScript(recording, dictation, screen)
                case .cover: await coverScript(recording, dictation, screen)
                case .settings: await settingsScript(recording, dictation, screen)
                case .window: await windowScript(recording, dictation, screen)
                case .find: await findScript(recording, dictation, screen)
                case .menu: await menuScript(recording, dictation, screen)
                case .call: await callScript(recording, dictation, screen)
                case .still: await stillScript(recording, dictation, screen)
                default: await ratingScript(recording)
                }
                return end(hold: 0)
            }
            if script == .viewer {
                // The list and its selection exist before the window does, so
                // the film opens on the recording, not on "Select a recording".
                screen.reloadRecordings()
                for _ in 0..<100 where screen.recordings.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                guard let first = screen.recordings.first else { return Self.quit("no screen recordings in the demo folder") }
                MainWindow.shared.show(.screenRecording(first.id))
            }
            window = makeWindow(recording: recording, dictation: dictation, screen: screen)
            // Let the lists load and the first layout settle before rolling.
            try? await Task.sleep(for: .seconds(2.5))
            switch script {
            case .meeting: await meetingScript(recording)
            case .viewer: await viewerScript()
            case .still, .cover, .rating, .pages, .page, .settings, .window, .find, .menu, .call: break   // above, without a window
            case .smoke:
                failures += await smokeScript(recording, dictation, screen)
                return end(hold: 0)
            }
            captureTimer?.invalidate()
            end(hold: 2.2)
        }
    }

    /// Closes the film and the app: exit 1 after any failure, or when a
    /// picture that was drawn never reached the folder.
    private func end(hold seconds: Double) {
        writer.finish(hold: seconds)
        let written = writer.frameCount
        if written == 0 { failures.append("no picture written") }
        if written < pictures { failures.append("\(pictures) pictures drawn, \(written) written") }
        if notChecked > 0 { Self.report("\(notChecked) not checked") }
        guard failures.isEmpty else {
            failures.forEach { Self.report("\(script) failed: \($0)") }
            exit(1)
        }
        guard incomplete.isEmpty else {
            incomplete.forEach { Self.report("\(script) incomplete: \($0)") }
            exit(3)
        }
        // `smoke-test.sh` looks for its line as well as the exit status.
        Self.report(script == .smoke ? "smoke passed: \(written) screens" : "wrote \(written) frames")
        NSApp.terminate(nil)
    }

    private func makeWindow(recording: RecordingController, dictation: DictationController, screen: ScreenRecordingController) -> NSWindow {
        // A fixed-size root, in a window that keeps its frame (`DemoWindow`):
        // left alone, the hosting view grows the window toward the split view's
        // minimum height, which an empty detail pane can push past the screen.
        let root = MainWindowView()
            .environmentObject(recording)
            .environmentObject(dictation)
            .environmentObject(screen)
            .environmentObject(covers ?? CoverController())   // set in `start()`; the window's views crash without one
            // Never started in demo mode: no record is read, nothing runs, no mark shows.
            .environmentObject(AfterMeetingController.sharedInstance())
            // Below the toolbar's 52 pt: with the window's height the page's end, where the player is, is cut off.
            .frame(width: windowSize.width, height: windowSize.height - 52)
        return present(root, size: windowSize, title: WindowText.title)
    }

    /// Settings as the app shows it: the same view and controllers the
    /// `Settings` scene injects, at the size its window opens with: 720 and
    /// the title bar's 32, or the title bar covers the sidebar's first row.
    private func makeSettingsWindow(recording: RecordingController, dictation: DictationController, screen: ScreenRecordingController) -> NSWindow {
        let root = SettingsView(height: 720)
            .environmentObject(recording)
            .environmentObject(dictation)
            .environmentObject(screen)
            .environmentObject(covers ?? CoverController())
            // Its `start()` is a no-op in demo mode: nothing listens to the mic.
            .environmentObject(MeetingDetectionController.sharedInstance())
            // Inert in demo mode: never creates Sparkle's updater, so General's Updates row
            // draws without a check or any network.
            .environmentObject(UpdaterController.sharedInstance())
            // Never started in demo mode (no hotkey, nothing sent); the Meetings page
            // shows its toggle off (`AppConfig` clears the settings on a demo launch).
            .environmentObject(LiveCheckController.sharedInstance())
            // Never started in demo mode: every switch shows off, nothing is written or asked for.
            .environmentObject(AfterMeetingController.sharedInstance())
        return present(root, size: CGSize(width: 780, height: 752), title: "Settings")
    }

    private func present<Root: View>(_ root: Root, size: CGSize, title: String) -> NSWindow {
        let window = DemoWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        // A hosting view straight in `contentView` of a window whose frame is
        // set from outside is the pattern CLAUDE.md warns about for the pill's
        // panel; here it holds because the root's fixed frame IS the window's
        // size, so SwiftUI never asks for another one.
        let host = NSHostingView(rootView: root)
        // The sidebar toggle, the detail toolbar and the title, as in the
        // app's own window.
        host.sceneBridgingOptions = .all
        window.contentView = host
        if let visible = NSScreen.main?.visibleFrame {
            window.pinnedFrame = CGRect(
                x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                width: size.width, height: size.height)
        }
        window.title = title
        window.toolbarStyle = .unified
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        // Light, like the part-1 stage around it — whatever the Mac is set to.
        window.appearance = NSAppearance(named: .aqua)
        // Behind every window of every app, and never key: the user keeps
        // working while it films.
        window.orderBack(nil)
        return window
    }

    // MARK: - Scripts

    private func meetingScript(_ recording: RecordingController) async {
        guard recording.recentMeetings.count >= 2 else { return failures.append("need at least two meetings") }
        MainWindow.shared.pick([recording.recentMeetings[0].id])
        await hold(1.0)
        await measureSections(["Tasks", "What each person said"])
        roll()
        caption = "A call, transcribed on your Mac and summarized"
        await hold(3.4)
        caption = "Tasks, with who owns them"
        await scroll(toSection: "Tasks", over: 1.0)
        await hold(2.4)
        caption = "Who said what, person by person"
        await scroll(toSection: "What each person said", over: 1.0)
        await hold(2.6)
        caption = "Every meeting is Markdown and JSON in ~/Kleoth"
        MainWindow.shared.pick([recording.recentMeetings[1].id])
        await hold(3.0)
    }

    private func viewerScript() async {
        await hold(1.0)
        roll()
        caption = "Screen recordings are transcribed on device"
        await hold(2.0)
        caption = "Playback highlights each word as it's said"
        NotificationCenter.default.post(name: DemoMode.playNotification, object: nil)
        await hold(9.0)
        caption = "An MP4 and its transcript, in ~/Kleoth"
        await hold(1.5)
    }

    private func stillScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard !Self.isDisplayAsleep else { return failures.append("the display is asleep: nothing can be captured") }
        guard let meeting = recording.recentMeetings.first(where: { $0.coverImageURL != nil }) else {
            return failures.append("no meeting with a cover in the demo folder (make-pages-data.ts --readme)")
        }
        recording.userName = "Wren"
        let provider = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        let main = MainWindow.shared, live = LiveCalls.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("call-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        answerIn(folder)
        screen.reloadRecordings()
        MenuModel.shared.opened(dictation)
        await soon("the menu's rows are read") { !screen.recordings.isEmpty && MenuModel.shared.dictation != nil }

        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            live.showInDemo([])
            recording.showInDemo(providerStatus: provider)
            main.pick([meeting.id])
            var window = await windowPage(recording, dictation, screen, windowSize, appearance)
            await wholeTranscript(look)
            await window.settleGlass()
            add(window, "meeting page \(look)")
            window.close()

            // As in the call pictures (`DemoCallChecks.swift`).
            let since = Date().addingTimeInterval(-1_105)
            CallPageDemo.now = CallPageDemo(
                levels: Self.talking, before: 90, isSeen: true, microphone: "MacBook Air Microphone",
                lastTime: LastTime(date: Date().addingTimeInterval(-7 * 86_400),
                                   summary: "The first boat leaves at 6:40 from May on. Ines asks the ferry company about the evening boat.",
                                   openTasks: ["Pell: count the lamps", "Ask the ferry company about the evening boat"]),
                readiness: .ready)
            var call = LiveCall(folder: folder, since: since)
            call.app = "Zoom"
            call.event = demoCall(since: since).event
            recording.showInDemo(recordingSince: since, providerStatus: provider)
            live.showInDemo([call])
            main.pick([])
            window = await windowPage(recording, dictation, screen, CGSize(width: windowSize.width, height: 546), appearance)
            live.showInDemo([call])
            main.open(call: call)
            await hold(0.8)
            for title in ["Checked during this call", "Last time"] { check(await window.click(on: title, all: true), "\(look): \(title) is there") }
            await window.settleGlass()
            add(window, "call page \(look)")
            window.close()
            CallPageDemo.now = nil

            show(.idle, recording, screen, provider)
            await still(Self.inApp(MenuView()), CGSize(width: 340, height: menuHeight()), "menu bar \(look)", appearance, keyWindow: true, corner: 14)
        }
        live.showInDemo([])
    }

    /// `rating`: what `CoverRatingRow` looks like in every state, which a demo
    /// launch never shows by itself, the page with it (a rated cover has no row
    /// until Rate This Cover…), and what Settings says about covers.
    private func ratingScript(_ recording: RecordingController) async {
        guard let covers, let meeting = recording.recentMeetings.first(where: { $0.coverImageURL != nil }) else {
            return failures.append("no meeting with a cover in the demo folder")
        }
        let record = CoverRecord(
            state: .drawn, style: CoverStyle.filmPoster.rawValue, createdAt: "2026-01-05T10:00:00Z",
            subject: "the lighthouse relaunch", hero: "a striped lighthouse", look: "two-colour lithograph")
        var rating = CoverRating(of: record)
        rating.stars = 4
        rating.liked = "The lighthouse reads at once, even in the list."
        rating.disliked = "Too dark"
        let chosen = CoverRatingDraft(record: record, rating: rating)
        var starsOnly = CoverRatingDraft(record: record, rating: nil)
        starsOnly.stars = 4

        for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            func still<Content: View>(_ content: Content, _ size: CGSize, _ caption: String, isMeetingPage: Bool = false) async {
                func inApp(_ content: Content) -> some View { content.environmentObject(recording).environmentObject(covers) }
                await self.still(inApp(content), size, "\(name) · \(caption)", appearance, keyWindow: isMeetingPage,
                                 isMeetingPage: isMeetingPage, grows: isMeetingPage ? { _ in inApp(content) } : nil)
            }
            func row(_ rating: CoverRating?, _ draft: CoverRatingDraft?, isWide: Bool = true) -> some View {
                CoverRatingRow(directory: meeting.directory, record: record, rating: rating, draft: draft, isWide: isWide)
                    .padding()
            }
            await still(row(nil, nil), CGSize(width: 700, height: 60), "asks")
            await still(row(nil, starsOnly), CGSize(width: 700, height: 170), "a star chosen")
            await still(row(nil, chosen, isWide: false), CGSize(width: 440, height: 270), "filled in, narrow")
            await still(row(rating, chosen), CGSize(width: 700, height: 170), "rated, open again")
            for (state, draft, isReopened, caption) in [
                (CoverRatingState.ask(record), CoverRatingDraft?.none, false, "the page asks"),
                (.ask(record), starsOnly, false, "the page, a star chosen"),
                (.rated(record, rating), nil, false, "the page, rated: no row"),
                (.rated(record, rating), nil, true, "the page, Rate This Cover…"),
            ] {
                covers.demoRating = (state, draft)
                if isReopened { covers.reopenRating(in: meeting.directory) }
                await still(MeetingDetailView(meeting: meeting), windowSize, caption, isMeetingPage: true)
                covers.closeRating(in: meeting.directory)
            }
            covers.demoRating = nil
            for engine in [CoverEngine.offValue] + CoverEngine.allCases.map(\.rawValue) {
                let form = Form {
                    SettingsCoversSection(
                        coverEngine: .constant(engine), coverAutomatic: .constant(true),
                        coverStyle: .constant(CoverSettings.randomStyleValue), coverModel: .constant(""), save: { _ in })
                }
                .formStyle(.grouped)
                await still(form, CGSize(width: 580, height: 400), "Settings · Covers · \(engine)")
            }
        }
    }

    /// One picture of a view, drawn into an image in a window that is never
    /// ordered in: it only gives the view a window's appearance and scale.
    /// `wait` is how long the view needs until it looks the way it stays. With
    /// `grows` a page taller than `size` is drawn at its whole height. A
    /// `keyWindow` draws as the window in use, and still never is. `content` as
    /// a meeting's page is also waited for until its transcript is drawn, and
    /// `change` is called before the picture is taken.
    func still<Content: View>(
        _ content: Content, _ size: CGSize, _ caption: String, _ appearance: NSAppearance.Name,
        wait: Double = 0.7, keyWindow: Bool = false, isMeetingPage: Bool = false, change: (() -> Void)? = nil,
        grows: ((CGFloat) -> Content)? = nil, corner: CGFloat = 0
    ) async {
        var size = size
        let window = (keyWindow ? DemoWindow.self : NSWindow.self).init(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The view goes before the next picture's state comes: Settings saves
        // what changed when it goes.
        defer { window.contentView = nil }
        window.appearance = NSAppearance(named: appearance)
        func show(_ content: Content) -> NSView {
            let host = NSHostingView(rootView: content
                .environmentObject(AfterMeetingController.sharedInstance())   // never started in demo mode
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor)))
            window.setContentSize(size)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return host
        }
        func settle() async {
            await hold(wait)
            if isMeetingPage { await wholeTranscript(caption) }
        }
        var host = show(content)
        await settle()
        if let grows {
            guard let scroll = isMeetingPage ? Self.meetingScrollView(in: window) : detailScrollView(in: window),
                  let document = scroll.documentView else {
                return failures.append("\(caption): no scroll view of the page")
            }
            // A page rests with a band of its cover: what is above that is not seen.
            let above = isMeetingPage ? scroll.contentView.bounds.minY : 0
            let missing = min(maxScrollOffset(of: scroll, document: document) - above, 4_000 - size.height)
            if missing > 0 {
                size.height += missing.rounded(.up)
                host = show(grows(size.height))
                await settle()
            }
        }
        if let change {
            change()
            await hold(wait)
        }
        pictures += 1
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return failures.append("\(caption): not drawn") }
        host.cacheDisplay(in: host.bounds, to: rep)
        add(rep, size, caption, corner: corner)
    }

    /// Waits until the meeting's page last opened has read and drawn all.
    func wholeTranscript(_ caption: String) async {
        for _ in 0..<800 where MeetingPageModel.shown?.isWhole != true { await hold(0.05) }
        if MeetingPageModel.shown?.isWhole != true { failures.append("\(caption): the transcript is not drawn to its end") }
    }

    /// The window as the window server has it.
    func add(_ page: DemoPage, _ caption: String) {
        pictures += 1
        guard let image = page.capture(), image.width > 1 else { return failures.append("\(caption): no capture of the window") }
        add(NSBitmapImageRep(cgImage: image), page.window.frame.size, caption)
    }

    /// Hands one picture to the writer. One flat colour is a view that drew nothing.
    func add(_ rep: NSBitmapImageRep, _ size: CGSize, _ caption: String, corner: CGFloat = 0) {
        guard let image = rep.cgImage else { return failures.append("\(caption): not drawn") }
        if Self.isFlat(rep) { failures.append("\(caption): an empty picture") }
        writer.add(image, pointSize: size, caption: caption, time: Double(pictures), corner: corner)
    }

    private nonisolated static func isFlat(_ rep: NSBitmapImageRep) -> Bool {
        guard let data = rep.bitmapData, rep.bitsPerPixel == 32 else { return false }
        let first = UnsafeRawPointer(data).loadUnaligned(as: UInt32.self)
        for y in 0..<rep.pixelsHigh {
            let row = UnsafeRawPointer(data + y * rep.bytesPerRow)
            for x in 0..<rep.pixelsWide where row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self) != first { return false }
        }
        return true
    }

    /// `make-pages-data.ts`'s meetings: by their day in January 2026, and by
    /// their day plus 100 in December 2025.
    func meetingsByDay(_ recording: RecordingController, _ days: [Int]) -> [Int: RecentMeeting]? {
        var meetings: [Int: RecentMeeting] = [:]
        for meeting in recording.recentMeetings where meeting.date.hasPrefix("2026-01") || meeting.date.hasPrefix("2025-12") {
            meetings[(meeting.date.hasPrefix("2025") ? 100 : 0) + (Int(meeting.date.suffix(2)) ?? 0)] = meeting
        }
        let missing = days.filter { meetings[$0] == nil }
        guard missing.isEmpty else {
            failures.append("no meetings \(missing) in the demo folder (make-pages-data.ts)")
            return nil
        }
        return meetings
    }

    /// `pages`: every state of a meeting on its page and in the lists, and the
    /// screens and notices nobody sees by opening the app once.
    private func pagesScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let covers else { return failures.append("no covers") }
        guard let meetings = meetingsByDay(recording, [Int](3...14) + [Int](101...114)) else { return }
        // The invented meetings' owner.
        recording.userName = "Wren"
        let listed = recording.recentMeetings.filter { $0.date.hasPrefix("2026-01") }
        let dictations = dictation.logStore.loadAll()
        guard let failed = dictations.first(where: \.isPending) else { return failures.append("no failed dictation in the demo folder") }
        func path(_ day: Int) -> String { meetings[day]!.directory.standardizedFileURL.path }
        func status(_ result: Result<ProviderFactory.Selection, ProviderError>) -> ProviderStatus {
            var snapshot = ProviderSnapshot(uniqueKeysWithValues: AIProvider.allCases.map { ($0, .unavailable(reason: "Not set up")) })
            if case .success(let selection) = result { snapshot[selection.provider] = .available(detail: "Signed in with ChatGPT") }
            return ProviderStatus(snapshot: snapshot, summary: result, dictation: .failure(.noProvider))
        }
        let codex = status(.success(.init(provider: .codex, model: "", fellThroughFrom: nil)))
        let noAI = status(.failure(.noProvider)), signedOut = status(.failure(.notSignedIn(tool: "Codex")))
        let busy: [String: MeetingWork] = [path(13): .waiting, path(8): .transcribing]
        let startFailure = "Could not start recording: the microphone is in use."
        let denied = SettingsAvailability.unavailable(status: SettingsKeychainStatus.userCanceled)
        let broken = SettingsAvailability.unavailable(status: SettingsKeychainStatus.decode)

        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            func draw<Content: View>(
                _ content: Content, _ width: CGFloat, _ height: CGFloat, _ caption: String,
                wait: Double = 0.7, isActive: Bool = false, grows: ((CGFloat) -> Content)? = nil
            ) async {
                func inApp(_ content: Content) -> some View {
                    content
                        .environmentObject(recording).environmentObject(dictation).environmentObject(screen).environmentObject(covers)
                        .environmentObject(UpdaterController.sharedInstance())
                        .environmentObject(MeetingDetectionController.sharedInstance())
                        .environmentObject(LiveCheckController.sharedInstance())
                }
                await still(inApp(content), CGSize(width: width, height: height), "\(look) · \(caption)", appearance,
                            wait: wait, keyWindow: isActive, grows: grows.map { build in { inApp(build($0)) } })
            }
            await meetingPictures(meetings, look, appearance, codex: codex, noAI: noAI, signedOut: signedOut)

            // The lists.
            for (work, name) in [([:], "at rest"), (busy, "one waiting, one transcribing")] {
                recording.showInDemo(work: work, providerStatus: codex)
                await draw(VStack(spacing: KleothMetrics.spacingXS) {
                    ForEach(listed) { meeting in
                        rowForPicture(meeting, recording)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(KleothMetrics.spacingS), 300, 860, "rows, \(name)")
            }
            // As in the focused list: the spinner and the texts are white there.
            recording.showInDemo(work: busy, providerStatus: codex)
            await draw(VStack(spacing: KleothMetrics.spacingXS) {
                ForEach([8, 10, 13, 12], id: \.self) { day in
                    rowForPicture(meetings[day]!, recording)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(KleothMetrics.spacingXS)
                        .background(Color(nsColor: .selectedContentBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .environment(\.backgroundProminence, .increased)
            .padding(KleothMetrics.spacingS), 300, 330, "rows, selected")
            recording.showInDemo(startFailure: startFailure, providerStatus: codex)
            await draw(WindowNotices().padding(), 304, 80, "over the list, failed start")
            await draw(RecordingStrip(title: "Harbour timetable review with the ferry company", since: Date(timeIntervalSinceNow: -754)) {} stop: {}.padding(), 252, 80, "over the narrowest list, recording")

            // The menu bar window and what can stand in it.
            screen.reloadRecordings()
            MenuModel.shared.opened(dictation)
            await soon("the menu's rows are read") { !screen.recordings.isEmpty && MenuModel.shared.dictation != nil }
            for state in MenuState.allCases {
                show(state, recording, screen, codex)
                await draw(MenuView(), 340, menuHeight(), "menu, \(state.rawValue)", isActive: true)
            }
            show(.idle, recording, screen, codex)
            await draw(DemoMenuBar(), 340, 150, "menu bar icon: idle, recording, working, failed, both")
            LiveCalls.shared.showInDemo([])
            recording.showInDemo(providerStatus: codex)
            await draw(VStack(spacing: KleothMetrics.spacingM) {
                ForEach(Array([AIInUse.named(.codex), .unnamed, .notSetUp].enumerated()), id: \.offset) {
                    CalendarSuggestionCard(summaryAI: $0.element, notNow: {}, enable: {})
                }
            }.padding(), 340, 400, "calendar card for an AI, one looked up, none")
            await draw(ConsentView().padding(), 340, 240, "consent in the menu")
            await draw(ConsentView(startsRecording: true), 420, 260, "consent window")
            for (state, name) in [(denied, "denied"), (broken, "broken")] {
                await draw(SettingsUnavailableContent(availability: state, isReading: false, retry: {}), 780, 560, "unreadable settings, \(name)")
                await draw(SettingsUnavailableCard(availability: state, isReading: false, retry: {}).padding(), 340, 220, "unreadable settings card, \(name)")
            }
            for count in [1, 3] { drawRemoveAlert(count, "\(look) · remove \(count)", appearance) }

            // A dictation without its text, and a Try Again that was refused.
            for note in [nil, DictationNote.failed("Add an ElevenLabs key in Settings first."), .copied] {
                let content = DictationRowContent(
                    entry: failed, dayTitle: "Yesterday", dayDate: "14 January", endsDay: true, time: "10:20", isOpen: false, isSelected: false,
                    isBusy: false, hasSound: note != .copied, note: note == .copied ? nil : note, isNarrow: false)
                await draw(DictationRow(content: content, retry: { _, _ in }), 720, 240,
                           note == nil ? "dictation failed" : note == .copied ? "dictation failed, its sound gone" : "dictation, Try Again refused")
            }

            // Settings, each page whole.
            for settingsPage in SettingsPage.allCases {
                UserDefaults.standard.set(settingsPage.rawValue, forKey: SettingsPage.storageKey)
                await draw(SettingsView(height: 1400), 780, 1400, "Settings, \(settingsPage.title)", wait: 1, grows: { SettingsView(height: $0) })
            }
            recording.showInDemo(providerStatus: noAI)
            UserDefaults.standard.set(SettingsPage.overview.rawValue, forKey: SettingsPage.storageKey)
            await draw(SettingsView(), 780, 560, "Settings, Overview, no AI", wait: 1)
            await draw(OnboardingView(startingAt: .permissions), 560, 600, "welcome, permissions, no AI", wait: 1.4)
            recording.showInDemo(providerStatus: codex)

            for step in OnboardingView.Step.allCases {
                await draw(OnboardingView(startingAt: step), 560, 600, "welcome, \(step)", wait: 1.4)
            }
        }
    }

    /// Remove Transcription's question, from the same texts: SwiftUI shows its
    /// own only over a window on screen.
    private func drawRemoveAlert(_ count: Int, _ caption: String, _ appearance: NSAppearance.Name) {
        let alert = NSAlert()
        alert.messageText = SettingsText.removeTranscripts(count)
        alert.informativeText = SettingsText.removeGoesToTrash
        // The app's own icon is not loaded yet in a copy that just started.
        alert.icon = Bundle.main.url(forResource: "Kleoth", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.window.appearance = NSAppearance(named: appearance)
        alert.layout()
        pictures += 1
        guard let view = alert.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return failures.append("\(caption): not drawn")
        }
        // The window's own backing is not part of what the view draws.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: appearance == .aqua ? 0.96 : 0.15, alpha: 1).setFill()
        view.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: rep)
        add(rep, view.bounds.size, caption)
    }

    /// `smoke`: the meeting page, the window's other two lists, then every
    /// Settings page, each captured once. A `Bundle.module` trap (#17, #22)
    /// fails the run by crashing it; the checks here fail it when a screen did
    /// not really draw — two screens that look exactly alike (a list or page
    /// that never switched), the fixture meeting missing from its page, or the
    /// shortcut recorder without its label. Returns the failures.
    private func smokeScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async -> [String] {
        var failures: [String] = []
        var seen: [Int: String] = [:]
        func shot(_ name: String) -> CGImage? {
            guard let window, let image = Self.picture(of: window) else {
                failures.append("\(name): no capture of the window")
                return nil
            }
            let hash = Self.pixelHash(image)
            if let earlier = seen[hash] { failures.append("\(name) looks exactly like \(earlier)") }
            seen[hash] = name
            writer.add(image, pointSize: window.frame.size, caption: name, time: Double(seen.count))
            return image
        }
        func expect(_ text: String, in image: CGImage?, on name: String, isShown: Bool = true) {
            guard let image else { return }
            let lines = Self.recognizeLines(in: image).map(\.0)
            guard lines.contains(where: { $0.localizedCaseInsensitiveContains(text) }) != isShown else { return }
            failures.append("\(name): \(isShown ? "no " : "")“\(text)” on screen (read: \(lines.prefix(16).joined(separator: " | ")))")
        }

        guard let meeting = recording.recentMeetings.first else {
            return ["no meeting listed from \(DemoMode.outputDir.path)"]
        }
        MainWindow.shared.pick([meeting.id])
        await hold(1.5)
        let meetingShot = "Meetings"
        let page = shot(meetingShot)
        for text in [Self.smokeFixturePhrase, "Tasks", WindowText.library] { expect(text, in: page, on: meetingShot) }
        MainWindow.shared.enter(.dictations)
        await hold(1.0)
        _ = shot("Dictations")
        MainWindow.shared.enter(.screenRecordings)
        await hold(1.0)
        _ = shot("Screen recordings")

        // Settings, page by page, through the page it remembers (`@AppStorage`).
        window?.orderOut(nil)
        window = makeSettingsWindow(recording: recording, dictation: dictation, screen: screen)
        // Stands on AI and Keys below what the page shows at first.
        let belowTheFold = "Add a key to see usage"
        for page in SettingsPage.allCases {
            // One of them as 0.10.0 remembered it.
            UserDefaults.standard.set(page == .aiAndKeys ? "accounts" : page.rawValue, forKey: SettingsPage.storageKey)
            await hold(1.2)
            let name = "Settings · \(page.title)"
            let image = shot(name)
            expect(smokeWord(on: page), in: image, on: name)
            if page == .aiAndKeys { expect(belowTheFold, in: image, on: name, isShown: false) }
        }
        // A jump: another page, then down to the section it names. A demo
        // launch reads and writes no AI app's settings.
        SettingsRouting.shared.go(to: .aiAndKeys, anchor: .aiApps)
        await hold(1.5)
        let jump = "Settings · to the AI apps"
        let landed = shot(jump)
        expect("Claude Desktop", in: landed, on: jump)
        expect(belowTheFold, in: landed, on: jump)
        return failures
    }

    /// Words that stand on the page itself, near its top, and neither in the
    /// sidebar nor in the title bar.
    private func smokeWord(on page: SettingsPage) -> String {
        switch page {
        case .overview: "Cloud transcription"
        // The recorder's placeholder comes from KeyboardShortcuts' own
        // bundle: without it the row shows the key, "record_shortcut" (#22).
        // A fresh demo copy has no shortcut set, so the placeholder shows.
        case .general: "Record Shortcut"
        case .meetings: "Offer to record calls"
        case .summaries: "Use personal context"
        case .dictation: "fn and shift to dictate"
        case .aiAndKeys: "ElevenLabs API key"
        case .automations: "Write a note for each meeting"
        case .permissions: "Accessibility"
        }
    }

    /// The capture's pixels, hashed: two screens alike to the byte hash alike.
    private nonisolated static func pixelHash(_ image: CGImage) -> Int {
        var hasher = Hasher()
        if let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        }
        return hasher.finalize()
    }

    // MARK: - Camera

    /// Starts the 20 fps capture.
    private func roll() {
        started = Date()
        capture()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { _ in
            MainActor.assumeIsolated { DemoDirector.current?.capture() }
        }
        RunLoop.main.add(timer, forMode: .common)
        captureTimer = timer
    }

    private func capture() {
        guard let window, let image = Self.picture(of: window) else { return }
        writer.add(image, pointSize: window.frame.size, caption: caption, time: Date().timeIntervalSince(started))
    }

    /// What the window server has for this window now, obscured or not. Copied: the image it gives reads its pixels when
    /// they are first used, and the writer comes to them later, when the page may have scrolled on.
    static func picture(of window: NSWindow) -> CGImage? {
        // Obsoleted in the macOS 15 SDK's Swift overlay when the deployment
        // target is 15+; at the app's 14.4 floor it builds. ScreenCaptureKit's
        // `SCScreenshotManager` is the replacement if the floor moves.
        guard let image = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution]
        ), image.width > 1, let space = image.colorSpace,
              let copy = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        copy.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return copy.makeImage()
    }

    func hold(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    // MARK: - Scrolling the meeting

    // Every offset below is measured from the document's top. A meeting's page
    // starts there with its whole picture, under the toolbar, and has no inset;
    // it opens at `MeetingPageScroll.rest`. A Settings page has the toolbar's
    // height as an inset, so at rest its clip starts at y = -inset. What a page
    // shows (`visibleHeight`) is the clip less its insets.

    /// How far down the meeting each section header sits, measured before the
    /// camera rolls.
    private var sectionOffsets: [String: CGFloat] = [:]

    /// Pages through the meeting and reads the headers off its own window
    /// with on-device text recognition. SwiftUI builds no accessibility tree
    /// while no assistive app is attached, and nothing in the view hierarchy
    /// knows where a section starts; the pixels do.
    private func measureSections(_ titles: [String]) async {
        guard let window, let scrollView = Self.meetingScrollView(in: window), let document = scrollView.documentView else {
            return failures.append("no scroll view of a meeting's page")
        }
        let clip = scrollView.contentView
        let visible = visibleHeight(of: scrollView)
        guard visible > 0 else { return failures.append("the detail scroll view has no height") }
        let maxOffset = maxScrollOffset(of: scrollView, document: document)
        var offset: CGFloat = 0
        while true {
            setOffsetFromTop(offset, clip: clip, document: document, in: scrollView)
            try? await Task.sleep(for: .milliseconds(300))
            if let image = Self.picture(of: window) {
                let visibleRect = clip.convert(clip.bounds, to: nil)
                // The page's own top edge, below the part of the clip that
                // runs under the toolbar: text above it is the toolbar's.
                let pageTop = visibleRect.maxY - insets(of: scrollView).top
                for (text, box) in Self.recognizeLines(in: image) {
                    // Vision's box is normalized, bottom-left origin — the
                    // window's own orientation.
                    let top = box.maxY * window.frame.height
                    let fromTop = pageTop - top
                    // Not what lies under the toolbar: the bar's title.
                    guard fromTop >= CoverPlace.bar, fromTop < visible, box.minX * window.frame.width > visibleRect.minX + insets(of: scrollView).left else { continue }
                    for title in titles where sectionOffsets[title] == nil
                        && Self.isHeader(text, titled: title) {
                        sectionOffsets[title] = offset + fromTop
                    }
                }
            }
            if titles.allSatisfy({ sectionOffsets[$0] != nil }) || offset >= maxOffset { break }
            offset = min(maxOffset, offset + visible * 0.6)
        }
        setOffsetFromTop(MeetingPageModel.shown?.scroll.rest ?? 0, clip: clip, document: document, in: scrollView)
        try? await Task.sleep(for: .milliseconds(300))
        for title in titles where sectionOffsets[title] == nil { failures.append("did not find the \(title) header") }
    }

    /// A line that is the title, or the title and the count beside it: "tasks" can be a word in the summary.
    private nonisolated static func isHeader(_ line: String, titled title: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line == title || line.hasPrefix(title + " ") && (line.hasSuffix(" open") || line.hasSuffix("All done"))
    }

    nonisolated static func recognizeLines(in image: CGImage) -> [(String, CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { ($0.string, observation.boundingBox) }
        }
    }

    /// Eases the meeting's scroll view until the section titled `title` sits
    /// just below the toolbar; without a measured header, a fixed step.
    private func scroll(toSection title: String, over seconds: Double) async {
        guard let window, let scrollView = Self.meetingScrollView(in: window), let document = scrollView.documentView else {
            return failures.append("no scroll view of a meeting's page")
        }
        let clip = scrollView.contentView
        let visible = visibleHeight(of: scrollView)
        let maxOffset = maxScrollOffset(of: scrollView, document: document)
        let current = offsetFromTop(clip: clip, document: document, in: scrollView)
        let target = min(maxOffset, max(0, sectionOffsets[title].map { $0 - CoverPlace.bar - 14 } ?? current + visible * 0.8))
        let steps = max(1, Int(seconds * 60))
        for step in 1...steps {
            let p = Double(step) / Double(steps)
            let eased = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
            setOffsetFromTop(current + (target - current) * eased, clip: clip, document: document, in: scrollView)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// The scroll view's top and bottom insets as they take effect. On macOS 26
    /// they are the scroll view's own `contentInsets` (probed); on 14.4–15 the
    /// effective one may live on the clip view instead (not probed), so this
    /// takes the larger of the two.
    private func insets(of scrollView: NSScrollView) -> (top: CGFloat, left: CGFloat, bottom: CGFloat) {
        let outer = scrollView.contentInsets
        let clip = scrollView.contentView.contentInsets
        return (max(outer.top, clip.top), max(outer.left, clip.left), max(outer.bottom, clip.bottom))
    }

    /// How much of the page the scroll view shows: the clip less the part
    /// under the toolbar (and any bottom inset).
    private func visibleHeight(of scrollView: NSScrollView) -> CGFloat {
        let edges = insets(of: scrollView)
        return scrollView.contentView.bounds.height - edges.top - edges.bottom
    }

    /// The furthest the page scrolls from rest: its last line at the bottom edge.
    private func maxScrollOffset(of scrollView: NSScrollView, document: NSView) -> CGFloat {
        max(0, document.frame.height - visibleHeight(of: scrollView))
    }

    private func offsetFromTop(clip: NSClipView, document: NSView, in scrollView: NSScrollView) -> CGFloat {
        let inset = insets(of: scrollView).top
        return document.isFlipped ? clip.bounds.minY + inset : document.frame.height - clip.bounds.maxY + inset
    }

    private func setOffsetFromTop(_ offset: CGFloat, clip: NSClipView, document: NSView, in scrollView: NSScrollView) {
        let inset = insets(of: scrollView).top
        let y = document.isFlipped ? offset - inset : document.frame.height - clip.bounds.height - offset + inset
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The tallest scroll view that reaches the window's right half: the page
    /// beside the sidebar. On macOS 26 the page also runs under the sidebar, so
    /// its left edge says nothing.
    private func detailScrollView(in window: NSWindow) -> NSScrollView? {
        Self.scrollViews(in: window)
            .filter { $0.convert($0.bounds, to: nil).maxX > window.frame.width / 2 }
            .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    /// The meeting page's, by its name: never the list's or a text's.
    static func meetingScrollView(in window: NSWindow) -> NSScrollView? {
        scrollViews(in: window).first { $0.identifier?.rawValue == MeetingPageScroll.name }
    }

    private static func scrollViews(in window: NSWindow) -> [NSScrollView] {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found
    }
}

@MainActor private func rowForPicture(_ meeting: RecentMeeting, _ recording: RecordingController) -> some View {
    let summary = MeetingPageContent(from: meeting.directory).summary.value
    return MeetingRow(content: MeetingRowContent(
        meeting: meeting, day: "", time: "10:00", facts: MeetingListFact(people: ["Ines", "Tomas"], firstSentence: summary?.tldr),
        condition: recording.condition(of: meeting), waiting: nil, showsCover: meeting.coverImageURL != nil, failedActions: [], hit: nil), isRenaming: false)
}

// MARK: - Window

/// The demo launch's application delegate: `DemoDirector.start()` and nothing else.
final class DemoAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { DemoDirector.start() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Draws as the active window — accent-coloured selection, coloured traffic
/// lights — while it is never key and the app is never active: a real key
/// window would take the user's keystrokes. AppKit asks these appearance
/// selectors (private, hence the ObjC names) rather than `isKeyWindow`. Demo
/// launches only; the script drives the window through the controllers.
private final class DemoWindow: NSWindow {
    /// The film's frame, kept whatever else asks for another one: the hosting
    /// view resizes its window toward the content's minimum size.
    var pinnedFrame: CGRect? {
        didSet { if let pinnedFrame { super.setFrame(pinnedFrame, display: true) } }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(pinnedFrame ?? frameRect, display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(pinnedFrame ?? frameRect, display: displayFlag, animate: false)
    }

    @objc(hasKeyAppearance) var demoHasKeyAppearance: Bool { true }
    @objc(hasMainAppearance) var demoHasMainAppearance: Bool { true }
    @objc(_hasKeyAppearance) func demoPrivateHasKeyAppearance() -> Bool { true }
    @objc(_hasMainAppearance) func demoPrivateHasMainAppearance() -> Bool { true }
    @objc(_hasActiveAppearance) func demoHasActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func demoHasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc(_hasActiveAppearanceForStandardWindowButton:) func demoHasActiveButton(_ button: Int) -> Bool { true }
}

// MARK: - Film writer

/// Composes each captured window onto the stage and writes it, off the main
/// thread. Everything it owns is touched only on `queue`.
private final class DemoFilmWriter: @unchecked Sendable {
    struct Stage {
        /// Stage size in points and the pixel scale it is written at.
        var scale: CGFloat
        var margin: CGFloat
        var captionBand: CGFloat
        /// Without a desktop behind the window and a caption over it.
        var isBare = false

        /// README GIF frames: 1 px per point, so the GIF needs no scaling.
        static let film = Stage(scale: 1, margin: 40, captionBand: 58)
        /// Retina stills, each captioned.
        static let still = Stage(scale: 2, margin: 56, captionBand: 56)
        /// The README's stills: the window and its shadow on nothing, so they lie on GitHub's light page and its dark one.
        static let bare = Stage(scale: 2, margin: 36, captionBand: 24, isBare: true)
    }

    private let directory: URL
    private let stage: Stage
    private let queue = DispatchQueue(label: "dev.kleoth.demo.film", qos: .userInitiated)
    private var entries: [(name: String, time: TimeInterval)] = []
    private var lastHash: Int?

    init(directory: URL, stage: Stage) {
        self.directory = directory
        self.stage = stage
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var frameCount: Int { queue.sync { entries.count } }

    /// Frames waiting on `queue`; each holds a Retina capture (~9 MB). Past
    /// `maxBacklog` a frame is dropped rather than letting memory grow — the
    /// concat list's real timings keep the film's pace either way.
    private let backlogLock = NSLock()
    private var backlog = 0
    private let maxBacklog = 40

    func add(_ window: CGImage, pointSize: CGSize, caption: String, time: TimeInterval, corner: CGFloat = 0) {
        backlogLock.lock()
        guard backlog < maxBacklog else { backlogLock.unlock(); return }
        backlog += 1
        backlogLock.unlock()
        queue.async { [self] in
            defer { backlogLock.lock(); backlog -= 1; backlogLock.unlock() }
            // A frame identical to the last one only lengthens it.
            var hasher = Hasher()
            hasher.combine(caption)
            if let data = window.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
                hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
            }
            let hash = hasher.finalize()
            guard hash != lastHash else { return }
            lastHash = hash
            guard let frame = compose(window, pointSize: pointSize, caption: caption, corner: corner) else { return }
            // A captioned still says in its name what it shows.
            let words = stage.scale > 1 ? caption.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) } : []
            let name = String(format: "frame-%04d", entries.count) + words.map { "-" + $0 }.joined() + ".png"
            guard write(frame, to: directory.appendingPathComponent(name)) else { return }
            entries.append((name, time))
        }
    }

    /// Writes `frames.txt`: every frame lasts until the next one, and the last
    /// is held `hold` seconds so a looping GIF rests before it restarts.
    func finish(hold: TimeInterval) {
        queue.sync {
            guard let last = entries.last else { return }
            var list = ""
            for (index, entry) in entries.enumerated() {
                let next = index + 1 < entries.count ? entries[index + 1].time : entry.time + hold
                list += "file '\(entry.name)'\nduration \(String(format: "%.4f", max(0.01, next - entry.time)))\n"
            }
            // The concat demuxer ignores the last duration unless the file repeats.
            list += "file '\(last.name)'\n"
            try? list.write(to: directory.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
        }
    }

    // MARK: Stage

    /// The part-1 stage: a light desktop with a teal glow, the window with a
    /// soft shadow, and the caption in a dark capsule above it.
    private func compose(_ window: CGImage, pointSize: CGSize, caption: String, corner: CGFloat) -> CGImage? {
        let size = CGSize(
            width: pointSize.width + stage.margin * 2,
            height: pointSize.height + stage.margin + stage.captionBand)
        guard let ctx = CGContext(
            data: nil, width: Int(size.width * stage.scale), height: Int(size.height * stage.scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: stage.scale, y: stage.scale)
        ctx.interpolationQuality = .high
        let bounds = CGRect(origin: .zero, size: size)

        // Desktop.
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        if !stage.isBare, let gradient = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.84, green: 0.89, blue: 0.95, alpha: 1),
            CGColor(srgbRed: 0.93, green: 0.91, blue: 0.95, alpha: 1),
        ] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: .zero, options: [])
        }
        if !stage.isBare, let glow = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.05, green: 0.58, blue: 0.53, alpha: 0.16),
            CGColor(srgbRed: 0.05, green: 0.58, blue: 0.53, alpha: 0),
        ] as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: 140, y: size.height - 70)
            ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 520, options: [])
        }

        // Window, shadow following its rounded corners.
        let rect = CGRect(x: stage.margin, y: stage.margin, width: pointSize.width, height: pointSize.height)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.28))
        // The window with its corners first, then its shadow.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        if corner > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            ctx.clip()
        }
        ctx.draw(window, in: rect)
        ctx.endTransparencyLayer()
        ctx.restoreGState()

        if !caption.isEmpty, !stage.isBare { drawCaption(caption, in: ctx, bounds: bounds, above: rect) }
        return ctx.makeImage()
    }

    private func drawCaption(_ text: String, in ctx: CGContext, bounds: CGRect, above window: CGRect) {
        let font = CTFontCreateUIFontForLanguage(.system, 15, nil)
            .map { CTFontCreateCopyWithSymbolicTraits($0, 15, nil, .boldTrait, .boldTrait) ?? $0 }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font as Any,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let height = ascent + descent
        let box = CGRect(
            x: bounds.midX - width / 2 - 16, y: (window.maxY + bounds.maxY) / 2 - (height + 12) / 2,
            width: width + 32, height: height + 12)
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 0.82))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil))
        ctx.fillPath()
        ctx.textPosition = CGPoint(x: box.minX + 16, y: box.minY + 6 + descent)
        CTLineDraw(line, ctx)
    }

    private func write(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
