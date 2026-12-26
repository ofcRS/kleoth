import AppKit
import KleothCore
import QuartzCore
import SwiftUI

/// The `menu` script: the menu bar window in a real `MenuBarExtra`, below the desktop picture and never with the keys; then the call page
/// in the app's window with a made-up recorder.
extension DemoDirector {
    func menuScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let board = ownClipboard() else { return }
        defer { board.releaseGlobally() }
        recording.userName = "Wren"
        guard !Self.isDisplayAsleep else { return failures.append("the display is asleep: nothing can be captured") }
        let codex = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        recording.showInDemo(providerStatus: codex)
        await menuWindowChecks(recording, dictation, screen, codex)
    }

    /// Everything the menu can show, one after the other, as the pictures and the checks use it.
    enum MenuState: String, CaseIterable {
        case idle, more, longest, empty, consent, unreadable, broken, notSaved = "not saved", elsewhere, accessibility, hidden, calendar, update
        case failedStart = "failed start", failedScreen = "failed screen", download, running = "an event that runs", everything
        case recording, recordingWaits = "recording, an update waits", recordingNoScreen = "recording, a failed screen", screen, both, saving, fullDay = "a full day"
    }

    private func upcoming(_ now: Date, from minutes: Double) -> [CalendarLookup.Upcoming] {
        let events: [(String, Double, [String])] = [
            ("Harbour timetable review", minutes, ["Ines", "Osric", "Pell"]), ("Lamp budget", 95, ["Pell"]), ("Ferry and lighthouse", 180, []),
        ]
        return events.map { title, minutes, people in
            // As in a calendar, on the minute.
            let start = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + minutes * 60)
            return .init(key: .init(id: title, start: start), title: title, start: start, end: start.addingTimeInterval(2_700), people: people)
        }
    }

    /// Puts the menu into this state. The dictation's words are gone while something records.
    func show(_ state: MenuState, _ recording: RecordingController, _ screen: ScreenRecordingController, _ provider: ProviderStatus) {
        let now = Date()
        var source = MenuNotices.Source()
        source.canDictate = true
        var failure: String?, events = upcoming(now, from: 26), since: Date?, work: [String: MeetingWork] = [:]
        var screenState = ScreenRecordingSessionMachine.State.idle, screenFailure: String?
        recording.consentAcknowledged = true
        recording.modelDownloadProgress = nil
        switch state {
        case .idle: break
        case .more: source.showsAll = true
        case .longest:
            events[0].title = "Harbour timetable review with the ferry company, the lamp room and everyone who carries the lens up the stairs"
            events[0].people = ["Wilhelmina-Alexandrina", "Bartholomew-Constantine", "Pell"]
            source.facts.availableUpdate = "10.17.12"
        case .empty: events = []
        case .consent: recording.consentAcknowledged = false
        case .unreadable: source.settings = .unavailable(status: SettingsKeychainStatus.userCanceled)
        case .broken: source.settings = .unavailable(status: SettingsKeychainStatus.decode)
        case .notSaved: source.writeFailure = -25308
        case .elsewhere:
            source.elsewhere = .init(path: "/Volumes/Harbour/Calls/meeting-2026-01-08-100000", reason: "The disk Harbour can't be reached. It is moved when the disk is back.")
        case .accessibility: source.facts.needsAccessibility = true
        case .hidden: source.facts.pillHiddenUntil = now.addingTimeInterval(3_000)
        case .calendar: source.facts.suggestsCalendar = true
        case .update: source.facts.availableUpdate = "0.17.0"
        case .failedStart: failure = "Could not start recording: the microphone is in use."
        case .failedScreen: screenFailure = ScreenRecordingNote.failure(.permissionStale)
        case .download: recording.modelDownloadProgress = 0.42
        case .running: events = upcoming(now, from: -12)
        case .everything:
            recording.consentAcknowledged = false
            source.facts.needsAccessibility = true
            failure = "Could not start recording: the microphone is in use."
            screenFailure = ScreenRecordingNote.failure(.permissionStale)
            recording.modelDownloadProgress = 0.42
        case .recording: since = now.addingTimeInterval(-1_105)
        case .recordingWaits:
            since = now.addingTimeInterval(-1_105)
            source.facts.waitingUpdate = "0.17.0"
            source.facts.needsAccessibility = true
            source.updateWaitsFor = "the meeting recording"
        case .recordingNoScreen:
            since = now.addingTimeInterval(-1_105)
            screenFailure = ScreenRecordingNote.failure(.permissionStale)
        case .fullDay:
            source.showsAll = true
            events += upcoming(now, from: 240) + upcoming(now, from: 300).prefix(1)
        case .screen: screenState = .recording(since: now.addingTimeInterval(-134))
        case .both:
            since = now.addingTimeInterval(-1_105)
            screenState = .recording(since: now.addingTimeInterval(-134))
        case .saving:
            if let first = recording.recentMeetings.first { work[LiveCall.id(first.directory)] = .saving }
        }
        LiveCalls.shared.showInDemo(since.map { [demoCall(since: $0)] } ?? [])
        recording.showInDemo(work: work, startFailure: failure, recordingSince: since, upcoming: events, providerStatus: provider)
        screen.showInDemo(screenState, failure: screenFailure)
        MenuModel.shared.showInDemo(source)
    }

    /// As high as its window would make it.
    func menuHeight() -> CGFloat { NSHostingView(rootView: Self.inApp(MenuView())).fittingSize.height }

    /// Nobody's, in a folder that isn't there.
    func demoCall(since: Date, title: String? = "Harbour timetable review", people: [String] = ["Ines", "Osric", "Pell"], app: String? = "Zoom") -> LiveCall {
        var call = LiveCall(folder: DemoMode.outputDir.appendingPathComponent("meeting-2026-01-20-153000", isDirectory: true), since: since)
        call.app = app
        if let title { call.event = CalendarEventFacts(title: title, participants: people, start: since, end: since.addingTimeInterval(2_700)) }
        return call
    }

    private func menuWindowChecks(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ provider: ProviderStatus
    ) async {
        func item(_ view: NSView?) -> NSStatusBarButton? { view.flatMap { $0 as? NSStatusBarButton ?? $0.subviews.lazy.compactMap(item).first } }
        for _ in 0..<60 where !NSApp.windows.contains(where: { item($0.contentView) != nil }) { await hold(0.05) }
        guard let button = NSApp.windows.lazy.compactMap({ item($0.contentView) }).first else { return failures.append("no menu bar item") }
        var window: NSWindow? { NSApp.windows.first(where: DemoMenuApp.isMenu) }
        func click() async {
            button.performClick(nil)
            await hold(0.5)
        }
        screen.reloadRecordings()
        await soon("the recordings are read") { !screen.recordings.isEmpty }
        show(.idle, recording, screen, provider)
        await click()
        guard let menu = window, menu.isVisible else { return failures.append("the menu didn't open") }
        check(menu.level.rawValue < Int(CGWindowLevelForKey(.desktopWindow)) && !menu.isKeyWindow, "below the desktop picture, without the keys")
        check(menu.frame.width == 340, "340 wide (\(menu.frame.width))")
        await soon("the last dictation is read") { MenuModel.shared.dictation != nil }
        let page = DemoPage(over: menu)

        // Each change is one change of the frame, from the top edge down, and the last line is in it.
        func change(to state: MenuState) async {
            let top = menu.frame.maxY, before = menu.frame.height, start = CACurrentMediaTime()
            var frames = [menu.frame]
            show(state, recording, screen, provider)
            while CACurrentMediaTime() - start < 0.5 {
                if frames.last != menu.frame { frames.append(menu.frame) }
                try? await Task.sleep(for: .milliseconds(4))
            }
            let words = page.lines(all: true).map(\.text)
            check(frames.count <= 2 && frames.allSatisfy { abs($0.maxY - top) < 1 } && words.contains { $0.contains("Quit") },
                  "\(state.rawValue): \(Int(before)) to \(Int(menu.frame.height)) in \(frames.count - 1) step, top \(Int(top)), Quit is seen (\(words.last ?? "nothing"))")
            add(page, state.rawValue)
            func says(_ expected: String...) {
                for one in expected { check(words.contains { $0.contains(one) }, "\(state.rawValue): says “\(one)”") }
            }
            func silent(_ expected: String...) {
                for one in expected { check(!words.contains { $0.contains(one) }, "\(state.rawValue): doesn't say “\(one)”") }
            }
            switch state {
            case .idle: says("Record Meeting", "Dictate", "Record Screen", "in 26 minutes", "2 more today", "Latest", "Copy")
            case .recording: says("18:", "Stop", "Harbour timetable review", "Zoom", "Record Screen"); silent("Record Meeting", "Dictate ", "more today")
            case .recordingWaits: says("0.17.0", "then reopens"); silent("Accessibility")
            case .screen: says("Recording the screen", "2:1", "Record Meeting"); silent("Record Screen", "more today")
            case .both: says("Harbour timetable review", "Recording the screen"); silent("Record Meeting", "Record Screen")
            case .recordingNoScreen: says("Record Screen", "Quit and reopen")
            case .fullDay: says("Lamp budget", "Show Less", "4 more today")
            case .saving: says("Saving", "Record Meeting")
            case .consent: says("consents")
            case .everything: says("Accessibility", "Quit and reopen", "42%")
            case .running: says("Now, since")
            case .update: says("0.17.0 is available", "Update")
            default: break
            }
        }
        for state in MenuState.allCases where state != .more && state != .longest {
            await change(to: state)
            if state != .idle { show(.idle, recording, screen, provider); await hold(0.2) }
        }
        let dictation = MenuModel.shared.dictation.map(DictationListing.preview) ?? "", start = String(dictation.prefix(12))
        check(!start.isEmpty && page.lines(all: true).contains { $0.text.contains(start) }, "the last dictation's words show")
        for state in [MenuState.recording, .screen] {
            await change(to: state)
            check(!page.lines(all: true).contains { $0.text.contains(start) }, "\(state.rawValue): not its words")
        }
        await change(to: .idle)

        // The icon.
        var icon: String { button.image?.accessibilityDescription ?? "nothing" }
        MenuBarWork.shared.follow(recording, screen)
        let width = button.frame.width
        await soon("the icon has a dot for the failed meetings (\(icon))") { icon == "Kleoth, something failed" }
        show(.saving, recording, screen, provider)
        await soon("and says that Kleoth works") { icon == "Kleoth, working, something failed" }
        for state in [MenuState.recording, .screen] {
            show(.idle, recording, screen, provider)
            await soon("idle again") { icon == "Kleoth, something failed" }
            show(state, recording, screen, provider)
            await hold(0.05)
            check(icon == "Kleoth, recording", "\(state.rawValue): said at once (\(icon))")
        }
        show(.idle, recording, screen, provider)
        for failed in recording.recentMeetings {
            for note in recording.condition(of: failed).notes where note.kind == .failure || note.kind == .notSent { recording.dismiss(note, in: failed.directory) }
        }
        await soon("✕ on each takes the dot away") { icon == "Kleoth" }
        check(button.frame.width == width && button.image?.isTemplate == true, "one width for all, in the bar's colour")
        let one = MenuBarIcon(isRecording: false, isWorking: true, hasFailed: false)
        check(Set([one, .init(isRecording: false, isWorking: false, hasFailed: false), .init(isRecording: true, isWorking: false, hasFailed: false),
                   .init(isRecording: false, isWorking: false, hasFailed: true), .init(isRecording: false, isWorking: true, hasFailed: true)]
            .map { MenuBarPicture.image($0).tiffRepresentation }).count == 5, "five different pictures")

        // Used.
        let height = menu.frame.height
        check(await page.click(on: "2 more today", all: true), "2 more today is there")
        check(menu.frame.height > height && page.lines(all: true).contains { $0.text.contains("Lamp budget") }, "and opens the others")
        check(await page.click(on: "Show Less", all: true), "Show Less is there")
        check(abs(menu.frame.height - height) < 1, "and closes them")
        await change(to: .update)
        let shown = MenuModel.shared.closed
        check(shown.isEmpty, "nothing was put away")
        MenuModel.shared.close(.update(version: "0.17.0", waits: false))
        await hold(0.3)
        check(!page.lines(all: true).contains { $0.text.contains("is available") }, "✕ takes the update away")

        // A closed one counts nothing.
        await change(to: .recording)
        await click()
        check(!menu.isVisible, "a click on the item closes it")
        let ticks = ElapsedClock.ticks
        await hold(3)
        check(ElapsedClock.ticks == ticks, "closed, its clock stands (\(ElapsedClock.ticks - ticks))")
        show(.idle, recording, screen, provider)
        await hold(0.3)
        await click()
        await hold(0.3)
        check(menu.isVisible && page.lines(all: true).contains { $0.text.contains("Record Meeting") }, "opened again in another state")

        // The second click on Stop, and a start after it.
        for (state, button) in [(MenuState.recording, "Record Meeting"), (.screen, "Record Screen")] {
            show(state, recording, screen, provider)
            await hold(0.3)
            let before = MenuModel.shared.demoStarts.count
            check(await page.click(on: "Stop", all: true), "\(state.rawValue): Stop is there")
            show(.idle, recording, screen, provider)
            await hold(0.2)
            check(await page.click(on: button, all: true), "\(state.rawValue): \(button) is there")
            check(MenuModel.shared.demoStarts.count == before, "\(state.rawValue): a click right after Stop starts nothing")
            await hold(1.1)
            await page.click(on: button, all: true)
            check(MenuModel.shared.demoStarts.count == before + 1, "\(state.rawValue): a later one does")
        }

        // With both recorded, the screen's Stop comes to where the meeting's was.
        await hold(1.1)
        show(.both, recording, screen, provider)
        await hold(0.3)
        let stops = MenuModel.shared.demoStops
        // Two Stops: the meeting's is the one beside its time.
        let lines = page.lines(all: true), time = lines.first { $0.text.contains("18:") }
        let stop = time.flatMap { time in lines.filter { $0.text.contains("Stop") }.min { abs($0.frame.midY - time.frame.midY) < abs($1.frame.midY - time.frame.midY) } }
        check(stop != nil, "both: the meeting's Stop is there")
        if let stop { await page.click(CGPoint(x: stop.frame.midX, y: stop.frame.midY)) }
        show(.screen, recording, screen, provider)
        await hold(0.2)
        check(await page.click(on: "Stop", all: true), "both: the other Stop is there")
        check(MenuModel.shared.demoStops == stops + 1, "both: a second click on Stop stops only one")
        await hold(1.1)
        await page.click(on: "Stop", all: true)
        check(MenuModel.shared.demoStops == stops + 2, "both: a later one stops the other")
        show(.recording, recording, screen, provider)
        await hold(0.2)
        await page.click(on: "Stop", all: true)
        check(MenuModel.shared.demoStops == stops + 3, "both: the meeting's Stop works right after the screen's")
        await hold(1.1)

        // Dictate waits until the menu is gone.
        let starts = MenuModel.shared.demoStarts.count
        let dictate = page.lines(all: true).first { $0.text.contains("Dictate") && !$0.text.contains("Dictated") }
        if let dictate { await page.click(CGPoint(x: dictate.frame.minX + 14, y: dictate.frame.midY)) }
        check(dictate != nil, "Dictate is there")
        await soon("Dictate starts") { MenuModel.shared.demoStarts.count > starts }
        check(!menu.isVisible && MenuModel.shared.demoStarts.last == false, "after the menu was gone")
        await click()
        if !menu.isVisible { await click() }
        check(menu.isVisible, "and one click opens it again")
        await click()
    }
}

/// The five icons as the bar tints them, and once four times as large.
struct DemoMenuBar: View {
    private static let icons = [(false, false, false), (true, false, false), (false, true, false), (false, false, true), (false, true, true)]
        .map { MenuBarIcon(isRecording: $0.0, isWorking: $0.1, hasFailed: $0.2) }

    var body: some View {
        VStack(spacing: 0) {
            ForEach([(Color.white, Color.black), (.black, .white), (.blue, .white), (.orange, .black)].indices, id: \.self) { index in
                let colors = [(Color.white, Color.black), (.black, .white), (.blue, .white), (.orange, .black)][index]
                bar(scale: 1).foregroundStyle(colors.1).background(colors.0)
            }
            bar(scale: 2.5).foregroundStyle(.primary)
        }
    }

    private func bar(scale: CGFloat) -> some View {
        HStack(spacing: 14) {
            ForEach(Self.icons.indices, id: \.self) { index in
                Image(nsImage: MenuBarPicture.image(Self.icons[index]))
                    .resizable()
                    .renderingMode(.template)
                    .frame(width: 20 * scale, height: 18 * scale)
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
    }
}

/// As `KleothApp` passes it.
private struct DemoMenuLabel: View {
    @EnvironmentObject private var recording: RecordingController
    @EnvironmentObject private var screen: ScreenRecordingController

    var body: some View { MenuBarIconView(isRecording: recording.isRecording || screen.isActive) }
}

/// The menu bar item, for the `menu` script.
struct DemoMenuApp: App {
    @NSApplicationDelegateAdaptor(DemoAppDelegate.self) private var delegate

    @MainActor static func isMenu(_ window: NSWindow) -> Bool { String(describing: type(of: window)).contains("MenuBarExtra") }

    /// Before the app runs. The menu's window is a panel that takes the keys of whoever uses the Mac, so it never becomes key.
    @MainActor static func prepare() {
        let below = Int(CGWindowLevelForKey(.desktopWindow)) - 1
        func swap(_ name: String, _ make: (IMP) -> Any) {
            guard let method = class_getInstanceMethod(NSWindow.self, Selector((name))) else { return }
            method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))))
        }
        typealias Sent = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
        typealias Plain = @convention(c) (NSWindow, Selector) -> Void
        typealias Level = @convention(c) (NSWindow, Selector, Int) -> Void
        for name in ["makeKeyAndOrderFront:", "orderFront:"] {
            swap(name) { system in
                let block: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
                    MainActor.assumeIsolated {
                        guard isMenu(window) else { return unsafeBitCast(system, to: Sent.self)(window, Selector((name)), sender) }
                        window.orderBack(nil)
                    }
                }
                return block
            }
        }
        for name in ["orderFrontRegardless", "makeKeyWindow"] {
            swap(name) { system in
                let block: @convention(block) (NSWindow) -> Void = { window in
                    MainActor.assumeIsolated {
                        guard isMenu(window) else { return unsafeBitCast(system, to: Plain.self)(window, Selector((name))) }
                        if name != "makeKeyWindow" { window.orderBack(nil) }
                    }
                }
                return block
            }
        }
        swap("setLevel:") { system in
            let block: @convention(block) (NSWindow, Int) -> Void = { window, level in
                MainActor.assumeIsolated { unsafeBitCast(system, to: Level.self)(window, Selector(("setLevel:")), isMenu(window) ? below : level) }
            }
            return block
        }
    }

    var body: some Scene {
        MenuBarExtra {
            DemoDirector.inApp(MenuView())
        } label: {
            DemoDirector.inApp(DemoMenuLabel())
        }
        .menuBarExtraStyle(.window)
    }
}
