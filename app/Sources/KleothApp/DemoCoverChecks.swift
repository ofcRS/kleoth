import AppKit
import KleothCore
import SwiftUI

/// The `page` script's second half: the cover at the page's top. What no test of the arithmetic can see: that no state the
/// window server gets is in a wrong place, that AppKit's own moves are not taken for the reader's, that clicks get where
/// they should, and that the window is given back. What is expected comes from `CoverPlace`, never from a number.
extension DemoDirector {
    func coverChecks(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        let wide = 5, bare = 113, hour = 115, square = 116, short = 117, damaged = 118, light = 119
        guard let covers, let meetings = meetingsByDay(recording, [wide, bare, hour, square, short, damaged, light]) else { return }
        let size = CGSize(width: 1_100, height: 760)

        func check(_ isTrue: Bool, _ what: String) {
            Self.report("\(isTrue ? "ok " : "BAD") \(what)")
            if !isTrue { failures.append(what) }
        }
        var plainPictures: [URL] = []
        defer { plainPictures.forEach { try? FileManager.default.removeItem(at: $0) } }
        func plainPicture(_ width: Int, _ height: Int) -> URL {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-demo-\(width)x\(height).png")
            plainPictures.append(file)
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            do { try picture?.representation(using: .png, properties: [:])?.write(to: file) } catch { failures.append("no picture: \(error)") }
            return file
        }
        func history(_ appearance: NSAppearance.Name = .aqua) async -> DemoPage {
            await windowPage(recording, dictation, screen, size, appearance)
        }
        func directory(_ day: Int) -> URL { meetings[day]!.directory }
        func choose(_ day: Int) { MainWindow.shared.pick([meetings[day]!.id]) }
        /// Changes the meeting as listed; the folder is not touched.
        func change(_ day: Int, _ change: (inout RecentMeeting) -> Void) {
            guard let index = recording.recentMeetings.firstIndex(where: { $0.id == meetings[day]!.id }) else { return failures.append("no meeting to change") }
            change(&recording.recentMeetings[index])
        }
        func open(_ day: Int) async -> MeetingPageScroll? {
            choose(day)
            await hold(0.3)
            await wholeTranscript(meetings[day]!.title)
            guard let page = MeetingPageModel.shown, page.content.metadata?.title == meetings[day]!.title else {
                failures.append("the page of \(meetings[day]!.title) did not open")
                return nil
            }
            return page.scroll
        }

        let window = await history()
        let states = DemoPageStates()

        // MARK: Opening

        for (day, name) in [(hour, "an hour"), (short, "a short meeting"), (square, "a square cover"), (damaged, "a cover that can't be read"), (bare, "no cover")] {
            states.start()
            guard let page = await open(day) else { return }
            let seen = states.seen.filter { $0.page === page }, wrong = seen.filter { abs($0.offset - $0.place.rest) > 0.5 }
            check(!seen.isEmpty && wrong.isEmpty && page.offset == page.rest, "\(name) opens at rest (\(Int(page.rest)); \(seen.count) states, \(wrong.count) elsewhere)")
            check(page.shownTextY != nil && !page.bar.isShown, "\(name): without the bar")
        }
        states.start()
        for day in [hour, short, square, wide] {
            choose(day)
            await hold(0.05)
        }
        await hold(1)
        let quick = states.seen.filter { abs($0.offset - $0.place.rest) > 0.5 }
        check(states.seen.count > 3 && quick.isEmpty, "four chosen quickly: every one opens at rest (\(states.seen.count) states)")

        // MARK: The window gets another size

        /// Every state in the right place, for a page put at `offset`, over these sizes and back.
        func resize(_ page: MeetingPageScroll, _ sizes: [CGSize], from start: CGFloat, _ name: String) async {
            window.scroll(to: start)
            await hold(0.2)
            let was = page.offset ?? -1, place = page.place.place(at: was), text = (page.shownTextY ?? 0) - was, width = page.width
            states.start()
            var wrong: [String] = [], widths: Set<CGFloat> = [width]
            func look(_ offset: CGFloat, _ now: CoverPlace, _ textY: CGFloat?, _ end: CGFloat) {
                let right = min(end, now.offset(keeping: place, from: was, textMoved: (textY ?? 0) - text - was))
                if abs(right - offset) > 0.6 { wrong.append("\(offset) for \(right)") }
            }
            for size in sizes + sizes.reversed() + [size] {
                window.resize(to: size)
                widths.insert(page.width)
                look(page.offset ?? -1, page.place, page.shownTextY, page.end)
                await hold(0.02)
            }
            for state in states.seen { look(state.offset, state.place, state.textY, state.end) }
            let isNewSize = sizes.contains { $0.width != size.width } ? widths.count > sizes.count / 2 : true
            check(isNewSize, "\(name): the column really got other widths (\(widths.count))")
            check(wrong.isEmpty, "\(name): every step in its place\(wrong.first.map { " (\(wrong.count) wrong, \($0))" } ?? "")")
            check(abs((page.offset ?? -1) - was) <= 0.5, "\(name): and back where it was (\(page.offset ?? -1) for \(was))")
        }
        let narrower = stride(from: 1_080.0, through: 760, by: -20).map { CGSize(width: $0, height: 760) }
        let heights = [740, 700, 600, 700, 960, 800].map { CGSize(width: 1_100, height: $0) }
        guard let shortPage = await open(short) else { return }
        await resize(shortPage, narrower, from: shortPage.rest, "a short meeting, narrower")
        await resize(shortPage, heights, from: shortPage.rest, "a short meeting, lower and higher")
        await resize(shortPage, narrower, from: shortPage.rest / 2, "a short meeting half way up, narrower")
        await resize(shortPage, [CGSize(width: 1_300, height: 900)], from: shortPage.rest, "a short meeting, zoomed")
        guard let page = await open(hour) else { return }
        for (start, name) in [(page.rest, "at rest"), (page.rest / 2, "half way up"), (0, "the whole picture"), (page.rest + 120, "just below rest"), (9_000, "in the transcript"), (.greatestFiniteMagnitude, "at the end")] {
            await resize(page, narrower, from: start, "an hour, \(name), narrower")
        }
        await resize(page, heights, from: page.rest, "an hour at rest, lower and higher")
        await resize(page, heights, from: .greatestFiniteMagnitude, "an hour at its end, lower and higher")
        window.scroll(to: page.rest)
        let shown = page.width
        await window.toggleSidebar()
        await soon("without the sidebar the page still rests", within: 8) { page.width > shown + 200 && page.offset == page.rest }
        await window.toggleSidebar()
        await soon("and with it again", within: 8) { page.width == shown && page.offset == page.rest }

        // MARK: Keys

        window.window.makeFirstResponder(nil)
        MeetingPageModel.shown?.takeKeys()
        window.scroll(to: 9_000)
        await window.press(.home)
        check(page.offset == page.rest, "Home goes to rest")
        await window.press(.home)
        check(page.offset == 0, "Home again to the whole picture")
        window.scroll(to: page.rest + 100)
        await window.press(.pageUp)
        check(page.offset == page.rest, "Page Up stops at rest (\(page.offset ?? -1))")
        await window.press(.pageUp)
        check(page.offset == 0, "and goes on when pressed again")
        window.scroll(to: page.rest + 20)
        await window.press(.up)
        check(page.offset == page.rest, "Up stops at rest")
        await window.press(.pageDown)
        check(page.offset == page.rest + size.height - 140, "Page Down skips no line under the bar or behind the player (\((page.offset ?? 0) - page.rest) pt)")

        // SwiftUI's own animated scroll came back one time in seven.
        var returned = 0, steps = 0
        for _ in 0..<20 {
            states.start()
            MeetingPageModel.shown?.play(from: 1_800)
            await hold(0.5)
            MeetingPageModel.shown?.player.toggle()
            steps = max(steps, Set(states.seen.map(\.offset)).count)
            _ = page.scroll(by: .home)
            await hold(0.4)
            if page.offset != page.rest { returned += 1 }
        }
        check(returned == 0, "Home after a click on a time stays, 20 times (\(returned) came back)")
        // A jump has two. How many a way has depends on how often a window that nobody sees is drawn.
        check(steps > 2, "and the way to the time is animated (\(steps) states)")

        // One that still ran took the place of the next one's.
        for gap in [0.08, 0.12, 0.17] {
            var off: [CGFloat] = []
            for _ in 0..<8 {
                MeetingPageModel.shown?.play(from: 900)
                await hold(0.6)
                for _ in 0..<4 { await window.press(.nextTime, wait: gap) }
                MeetingPageModel.shown?.player.toggle()
                await hold(0.5)
                let landed = page.offset ?? -1
                MeetingPageModel.shown?.showHeardTurn()
                await hold(0.5)
                if abs(landed - (page.offset ?? -1)) > 1 { off.append(landed - (page.offset ?? -1)) }
            }
            check(off.isEmpty, "15 s on, four times every \(Int(gap * 1_000)) ms: the page is at the turn that is heard (\(off.count) of 8 not, \(off))")
        }

        // MARK: Clicks and the bar

        window.scroll(to: page.rest)
        await hold(0.2)
        let model = MeetingPageModel.shown, x = size.width - page.width / 2
        func fromTop(_ y: CGFloat) -> CGPoint { CGPoint(x: x, y: size.height - y) }
        for (offset, y, name) in [(page.rest, CoverPlace.bar + 6, "just under the toolbar"), (page.rest, 170, "on the band"), (0, 60, "on the whole picture"), (0, 280, "further down on it")] {
            window.scroll(to: offset)
            await hold(0.2)
            let before = model?.demoOpened.count ?? 0
            await window.click(fromTop(y))
            for _ in 0..<10 where model?.demoOpened.count == before { await hold(0.1) }
            let opened = (model?.demoOpened.count ?? 0) - before
            check(opened == 1, "a click \(name) opens the cover (\(opened) times)")
        }
        let height = page.place.height
        window.scroll(to: height - CoverPlace.bar)
        check(!page.bar.isShown, "no bar while 52 pt of the picture are left")
        window.scroll(to: height - CoverPlace.bar + 1)
        check(page.bar.isShown && !page.bar.showsTitle, "the bar comes with less, without the title")
        window.scroll(to: height + 300)
        await hold(0.4)
        check(page.bar.isShown && page.bar.showsTitle, "and has the title once the page's own is under it")
        await window.click(CGPoint(x: size.width - page.width + 30, y: size.height - 26))
        check(page.offset == page.rest, "a click on the bar goes to rest (\(page.offset ?? -1))")
        guard let scroll = await open(short) else { return }
        window.scroll(to: .greatestFiniteMagnitude)
        check(scroll.offset == scroll.rest && !scroll.bar.isShown, "a short meeting never gets the bar")

        // MARK: While the transcript is drawn

        choose(bare)
        await hold(0.5)
        choose(hour)
        var early: MeetingPageModel?
        for _ in 0..<600 where early == nil {
            await hold(0.01)
            if let shown = MeetingPageModel.shown, shown.content.metadata?.title == meetings[hour]!.title, shown.drawing.blocks > 1 { early = shown }
        }
        guard let early else { return failures.append("no hour that is still being drawn") }
        let blocks = early.drawing.blocks
        states.start()
        await window.swipe(240)
        let after = early.drawing.blocks, went = states.seen.map(\.offset)
        check(!early.isWhole && after > blocks, "blocks are drawn meanwhile (\(blocks) to \(after))")
        check(early.scroll.offset == early.scroll.rest + 240 && went == went.sorted(), "a swipe goes as far as the fingers (\((early.scroll.offset ?? 0) - early.scroll.rest) pt)")
        await wholeTranscript("the hour")
        check(early.scroll.offset == early.scroll.rest + 240, "and the page stays there when all is drawn")

        // MARK: A cover comes, changes and goes

        func cover(_ day: Int?) {
            change(bare) {
                $0.coverImageURL = day.flatMap { meetings[$0]!.coverImageURL }
                $0.coverModifiedAt = day.flatMap { meetings[$0]!.coverModifiedAt }
            }
        }
        for start in [CGFloat(0), 60, 6_000, .greatestFiniteMagnitude] {
            for isDrawing in [false, true] {
                covers.showInDemo(engine: .codex, drawing: isDrawing ? [directory(bare)] : [])
                guard let page = await open(bare) else { return }
                window.scroll(to: start)
                await hold(0.3)
                let name = "\(start > 9_999 ? "at the end" : "\(Int(start)) pt down")\(isDrawing ? ", Drawing a cover…" : "")"
                func text() -> CGFloat { (page.shownTextY ?? 0) - (page.offset ?? 0) }
                func same(_ name: String, _ change: () -> Void) async {
                    let was = text()
                    states.start()
                    change()
                    await hold(0.6)
                    let moved = states.seen.map { abs(($0.textY ?? 0) - $0.offset - was) }.max() ?? 99
                    check(moved <= 0.5, "\(name): the text stays (\(moved) pt)")
                }
                func rests(_ name: String, _ change: () -> Void) async {
                    states.start()
                    change()
                    await hold(0.6)
                    let wrong = states.seen.filter { abs($0.offset - $0.shownRest) > 0.5 }
                    check(wrong.isEmpty && page.offset == page.rest && page.rest > 0,
                          "\(name): the page goes to rest at once (\(wrong.map { "\($0.offset) for \($0.shownRest)" }) of \(states.seen.count))")
                }
                let arrives = { covers.showInDemo(engine: .codex); cover(hour) }
                if start == 0 {
                    await rests("a cover comes, \(name)", arrives)
                    await rests("a square one, \(name)") { cover(square) }
                } else {
                    await same("a cover comes, \(name)", arrives)
                    check(page.offset! > page.rest, "\(name): and it is above")
                    await same("a square one, \(name)") { cover(square) }
                    await same("a line comes, \(name)") { covers.showInDemo(engine: .codex, drawing: [directory(bare)]) }
                    await same("and goes, \(name)") { covers.showInDemo(engine: .codex) }
                }
                if start >= 6_000 { await same("the cover goes, \(name)") { cover(nil) } } else { cover(nil) }
                await hold(0.4)
                check(page.rest == 0 && (start > 0 || page.offset == 0), "\(name): and it is gone (\(page.offset ?? -1))")
            }
        }
        // While the page is on its way to a time: that turn moves too.
        for delay in [0.0, 0.06, 0.1] {
            var off: [CGFloat] = []
            for _ in 0..<4 {
                cover(nil)
                guard let page = await open(bare) else { return }
                window.scroll(to: 3_000)
                await hold(0.2)
                MeetingPageModel.shown?.play(from: 900)
                if delay > 0 { await hold(delay) }
                cover(hour)
                // The cover is laid out and the page stands at the turn, far below 9,000 pt. A busy Mac takes longer.
                var last: CGFloat = -1
                for _ in 0..<100 {
                    await hold(0.05)
                    let now = page.offset ?? -1
                    if now > 9_000, now == last, !page.isOnItsWay, page.rest > 0, page.shownRest == page.rest { break }
                    last = now
                }
                MeetingPageModel.shown?.player.toggle()
                let landed = page.offset ?? -1
                MeetingPageModel.shown?.showHeardTurn()
                await hold(0.3)
                if abs(landed - (page.offset ?? -1)) > 1 { off.append(landed - (page.offset ?? -1)) }
            }
            check(off.isEmpty, "a cover comes \(Int(delay * 1_000)) ms into a jump: the page gets to the turn (\(off.count) of 4 not, \(off))")
        }

        // A jump at once while the page glides ends the glide: what comes above later doesn't bring the page back to that turn.
        cover(nil)
        for time in 1...3 {
            guard let page = await open(bare) else { return }
            var wasGliding = false
            for _ in 0..<10 where !wasGliding {
                window.scroll(to: 3_000)
                await hold(0.3)
                MeetingPageModel.shown?.play(from: 900)
                for _ in 0..<50 where !page.isOnItsWay { await hold(0.005) }
                wasGliding = page.isOnItsWay
                MeetingPageModel.shown?.showHeardTurn()
                await hold(0.5)
                MeetingPageModel.shown?.player.pause()
            }
            window.scroll(to: 4_000)
            await hold(0.3)
            let before = page.shownTextY ?? 0
            covers.showInDemo(engine: .codex, drawing: [directory(bare)])
            await soon("a line comes", within: 5) { (page.shownTextY ?? 0) > before }
            await hold(0.4)
            let line = (page.shownTextY ?? 0) - before
            check(wasGliding && page.offset == 4_000 + line, "a jump during a glide, time \(time): a line that comes later moves nothing (\((page.offset ?? -1) - line) for 4000)")
            covers.showInDemo(engine: .codex)
            await hold(0.3)
        }

        // Another picture as high as the old one gives nothing on the page another size.
        let sameHeight = plainPicture(1_365, 768)
        cover(wide)
        guard let again = await open(bare) else { return }
        window.scroll(to: 4_000)
        await hold(0.2)
        let oldPlace = again.place, oldHead = again.head
        change(bare) { $0.coverImageURL = sameHeight }
        await hold(0.4)
        check(again.head != oldHead && again.place == oldPlace, "another cover, as high as the old one")
        window.scroll(to: 4_600)
        await hold(0.3)
        check(again.offset == 4_600, "then the reader scrolls (\(again.offset ?? -1))")
        let before = again.shownTextY ?? 0
        covers.showInDemo(engine: .codex, drawing: [directory(bare)])
        await hold(0.4)
        let line = (again.shownTextY ?? 0) - before
        check(line > 0 && again.offset == 4_600 + line, "and a line that comes moves nothing (\(again.offset ?? -1))")
        covers.showInDemo(engine: .codex)

        // A lower picture and a line that makes up for it: the page's height stays.
        cover(wide)
        guard let level = await open(bare) else { return }
        window.scroll(to: level.rest)
        let whole = level.end, rest = level.rest, lower = plainPicture(Int(level.width), Int(level.place.height - line))
        await hold(0.3)
        covers.showInDemo(engine: .codex, drawing: [directory(bare)])
        change(bare) { $0.coverImageURL = lower }
        await hold(0.4)
        check(level.end == whole && level.offset == level.rest && level.rest == rest - line,
              "a lower cover and a line of the same height: the page rests (\(level.offset ?? -1) for \(level.rest))")
        cover(nil)
        covers.showInDemo(engine: nil)

        // MARK: Copy and "…" keep their place

        change(hour) { $0.title = "The harbour office and the ferry company on the new winter timetable, the glass and the budget of the tower for the year" }
        guard let titled = await open(hour) ?? MeetingPageModel.shown?.scroll else { return }
        failures.removeAll { $0 == "the page of \(meetings[hour]!.title) did not open" }
        window.scroll(to: titled.place.height + 400)
        await hold(0.4)
        func buttons(_ width: CGFloat, _ name: String) async {
            window.resize(to: CGSize(width: width, height: 760))
            await hold(0.8)
            let right = window.toolbarItems.map(\.maxX).max() ?? 0
            check(window.toolbarItems.count >= 4 && !window.hidesToolbarItems && width - right < 12, "\(name) \(Int(width)): Copy and … in the corner (\(width - right) pt, bar \(titled.bar.maxWidth))")
        }
        for width in [1_100.0, 1_020, 960, 860, 760] { await buttons(width, "window") }
        window.resize(to: size)
        await window.toggleSidebar()
        for width in [1_100.0, 760, 860, 1_100, 780, 760] { await buttons(width, "without the sidebar") }
        window.resize(to: size)
        await window.toggleSidebar()

        // MARK: Other pages of the window

        check(window.window.titlebarAppearsTransparent && window.window.titleVisibility == .hidden && window.window.title == WindowText.title,
              "a meeting clears the title bar, and the window's title is not drawn")
        choose(square)
        await hold(0.5)
        check(window.window.titlebarAppearsTransparent && window.window.titleVisibility == .hidden, "also after another one")
        change(square) { $0.title = "Older paint" }
        await hold(0.3)
        check(window.window.titlebarAppearsTransparent && window.window.title == WindowText.title, "and with a new title")
        MainWindow.shared.enter(.dictations)
        await hold(0.8)
        check(!window.window.titlebarAppearsTransparent && window.window.titleVisibility == .hidden, "Dictations gets it back")
        MainWindow.shared.enter(.meetings)
        await hold(0.8)
        check(window.window.titlebarAppearsTransparent && window.window.titleVisibility == .hidden, "and a meeting clears it again")

        // MARK: A small window (design §1.1)

        guard await open(wide) != nil else { return }
        window.resize(to: CGSize(width: 960, height: 640))
        await hold(0.6)
        let lines = window.lines(), player = 14 + MeetingPageMetrics.playerHeight
        for task in ["Send the relaunch notice", "Order new filters", "Be at the pier"] {
            check(lines.contains { $0.text.contains(task) && $0.frame.minY > player }, "960×640 at rest: “\(task)” is seen above the player")
        }
        add(window, "960×640, at rest")
        window.close()

        // MARK: The buttons on a cover

        // Where both changed, to dark and to light. Without one of each this proves nothing.
        var compared: Set<Bool> = []
        let sides = [(NSAppearance.Name.aqua, "light, on a dark cover", wide, Color(red: 0.06, green: 0.1, blue: 0.12)),
                      (.darkAqua, "dark, on a light cover", light, Color(red: 0.94, green: 0.91, blue: 0.84))]
        for (appearance, name, day, colour) in sides {
            let window = await history(appearance)
            guard let page = await open(day) else { return }
            let control = DemoGlassControl(colour, size: size, appearance: appearance)
            let isDark = appearance == .darkAqua
            // Glass that never moves agrees with every other place by chance: a change counts only after both agreed before it.
            var agreed = false
            for (offset, isOnCover, place) in [(page.rest, true, "opened"), (.greatestFiniteMagnitude, false, "scrolled down"), (page.rest, true, "and back")] {
                let start = CACurrentMediaTime(), wants = isOnCover != isDark
                var ours = false, others = false
                // It can take long in a window that nobody sees. Without this the next check would prove nothing.
                func follow(within seconds: Double) async {
                    window.scroll(to: offset)
                    control.scroll(onCover: isOnCover)
                    let start = CACurrentMediaTime()
                    while CACurrentMediaTime() - start < seconds, !ours || (!others && !compared.contains(wants)) {
                        if !ours { ours = DemoGlassControl.isDark(window) == wants }
                        if !others { others = control.isDark == wants }
                        await hold(0.05)
                    }
                }
                // The window server may have been busy: once more.
                await follow(within: Self.isScreenLocked ? 5 : 40)
                if !ours, !Self.isScreenLocked {
                    window.scroll(to: isOnCover ? .greatestFiniteMagnitude : page.rest)
                    control.scroll(onCover: !isOnCover)
                    await hold(1)
                    others = false
                    await follow(within: 40)
                }
                if ours, others, agreed { compared.insert(wants) }
                agreed = ours && others
                let what = "\(name), \(place): the buttons' glass follows (\(Int(CACurrentMediaTime() - start)) s, a bare window's \(others ? "too" : "doesn't"))"
                let verdict = DemoGlassControl.verdict(ours: ours, control: others)
                switch verdict {
                case .follows: check(true, what)
                // Nothing is composited behind a locked screen.
                case _ where Self.isScreenLocked: skip(what)
                case .fails: check(false, what)
                case .notChecked: skip(what, because: "macOS doesn't change the glass of a bare window either")
                }
                await window.settleGlass()
                let contrast = window.buttons(2).map { ($0.contrast * 10).rounded() / 10 }
                let readable = "\(name), \(place): Copy and … can be read (\(contrast))"
                if verdict == .follows { check(contrast.count == 2 && contrast.allSatisfy { $0 > 4.5 }, readable) }
                else { skip(readable, because: "their glass didn't change") }
                add(window, "\(name), \(place)")
            }
            window.close()
            control.close()
        }
        for (isDark, name) in [(true, "dark"), (false, "light")] where !compared.contains(isDark) {
            incomplete.append("no glass changed to \(name) in our window and in a bare one: run it again, with the screen on and unlocked")
        }

        // MARK: Colours

        for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let window = await history(appearance)
            guard let page = await open(hour) ?? MeetingPageModel.shown?.scroll else { return }
            failures.removeAll { $0 == "the page of \(meetings[hour]!.title) did not open" }
            window.scroll(to: page.place.height + 1_000)
            await hold(0.6)
            // In the page's side margin, where there is nothing but the background, above and under the bar's edge.
            let x = size.width - 26, bar = window.color(at: CGPoint(x: x, y: size.height - 5)), under = window.color(at: CGPoint(x: x, y: size.height - 75))
            check(DemoPage.isClose(bar, under, within: 3), "\(name): the bar has the page's colour (\(bar) and \(under))")
            // The list's rows end under its header, though the title bar is clear.
            guard let rows = window.list else { failures.append("no list"); continue }
            // Its scroll view goes on under the sidebar.
            let end = rows.convert(rows.bounds, to: nil).maxX, start = end - WindowLayout.shared.list
            var heads: [[Int]] = []
            for offset in [CGFloat(400), 409, 423, 440] {
                rows.contentView.scroll(to: CGPoint(x: 0, y: offset))
                rows.reflectScrolledClipView(rows.contentView)
                await hold(0.5)
                heads.append(window.row(fromTop: 60, x: start + 12...end - 12) + window.row(fromTop: 112, x: start + 12...start + 72))
            }
            let most = heads.dropFirst().map { zip($0, heads[0]).map { abs($0 - $1) }.max() ?? 255 }.max() ?? 255
            check(most < 12, "\(name): no row of the list shows through its header (\(most))")
            add(window, "\(name) · the bar, and the list scrolled")
            window.close()
        }
        recording.showInDemo(providerStatus: nil)
    }
}

/// `cover`: the page's top as pictures, light and dark.
extension DemoDirector {
    func coverScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        let wide = 5, bare = 113, hour = 115, square = 116, short = 117, damaged = 118, light = 119
        guard let meetings = meetingsByDay(recording, [wide, bare, hour, square, short, damaged, light]) else { return }
        defer { MeetingPageModel.demoReducesMotion = false }
        for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let size = CGSize(width: 1_100, height: 760)
            let window = await windowPage(recording, dictation, screen, size, appearance)
            func shot(_ caption: String, _ offset: (CoverPlace) -> CGFloat) async {
                guard let page = MeetingPageModel.shown?.scroll else { return failures.append("\(caption): no page") }
                window.scroll(to: offset(page.place))
                await window.settleGlass()
                add(window, "\(name) · \(caption) · \(Int(page.offset ?? -1)) pt")
            }
            func open(_ day: Int) async {
                MainWindow.shared.pick([meetings[day]!.id])
                await hold(0.6)
                await wholeTranscript(meetings[day]!.title)
            }
            await open(wide)
            await shot("at rest") { $0.rest }
            await shot("scrolled up a little") { $0.rest * 0.6 }
            await shot("the whole picture") { _ in 0 }
            await shot("scrolled down, 40 pt of the picture left") { $0.height - 40 }
            await open(hour)
            await shot("scrolled down, the slim bar") { $0.height + 600 }
            MeetingPageModel.demoReducesMotion = true
            await open(wide)
            await shot("Reduce Motion, at rest") { $0.rest }
            await shot("Reduce Motion, up 20 pt") { $0.rest - 20 }
            await shot("Reduce Motion, half way up") { $0.rest / 2 }
            MeetingPageModel.demoReducesMotion = false
            for (day, what) in [(square, "a square cover"), (short, "three sentences"), (damaged, "a cover that can't be read"), (bare, "no cover")] {
                await open(day)
                await shot("\(what), at rest") { $0.rest }
                if day == square || day == short { await shot("\(what), the whole picture") { _ in 0 } }
                if day == damaged || day == bare { await shot("\(what), scrolled down") { $0.height + 200 } }
            }
            await open(wide)
            window.resize(to: CGSize(width: 960, height: 640))
            await shot("960×640, at rest") { $0.rest }
            await window.toggleSidebar()
            for width in [1_400.0, 460] {
                window.resize(to: CGSize(width: width, height: 760))
                await hold(0.6)
                await shot("without the sidebar \(Int(width)), at rest") { $0.rest }
                await shot("without the sidebar \(Int(width)), the whole picture") { _ in 0 }
                await shot("without the sidebar \(Int(width)), scrolled down") { $0.height + 300 }
            }
            window.close()
        }
    }

    /// The app's window, out of sight. Its last size and its sidebar are forgotten: nothing hides it but the script.
    func windowPage(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController,
        _ size: CGSize, _ appearance: NSAppearance.Name = .aqua
    ) async -> DemoPage {
        let window = DemoPage(
            MainWindowView()
                .environmentObject(recording).environmentObject(dictation).environmentObject(screen)
                .environmentObject(covers ?? CoverController())
                .environmentObject(AfterMeetingController.sharedInstance()).environmentObject(LiveCheckController.sharedInstance())
                .environmentObject(UpdaterController.sharedInstance()),
            size: size, appearance: appearance, isMainWindow: true)
        await hold(1)
        return window
    }
}

/// Every state of the open page that CoreAnimation is about to hand over.
@MainActor final class DemoPageStates {
    struct State {
        weak var page: MeetingPageScroll?
        var offset, end: CGFloat
        var place: CoverPlace
        var textY: CGFloat?
        var shownRest: CGFloat
    }

    private(set) var seen: [State] = []
    private var observer: BeforeCommit?

    init() { observer = BeforeCommit(order: 999) { [weak self] in self?.look() } }

    func start() { seen = [] }

    private func look() {
        guard let page = MeetingPageModel.shown?.scroll, let offset = page.offset, page.width > 0 else { return }
        let state = State(page: page, offset: offset, end: page.end, place: page.place, textY: page.shownTextY, shownRest: page.shownRest ?? 0)
        if let last = seen.last, last.page === page, last.offset == offset, last.place == state.place, last.textY == state.textY, last.end == state.end, last.shownRest == state.shownRest { return }
        seen.append(state)
    }
}

extension DemoPage {
    /// The window's list, never the sidebar.
    var table: NSTableView? { views { $0.identifier == ListMarker.identifier }.first as? NSTableView }
    var list: NSScrollView? { table?.enclosingScrollView }

    /// The sidebar marks the section that is shown. SwiftUI can lose that when a count changes with it.
    var sidebarSelects: Bool {
        guard let sidebar = views({ ($0 as? NSTableView)?.effectiveStyle == .sourceList }).first as? NSTableView else { return false }
        let main = MainWindow.shared, repeating = main.repeating(main.all)
        let after = main.all.allSatisfy(\.isTranscribed) ? 5 : 7
        let row = switch main.section {
        case .meetings: 1
        case .dictations: 2
        case .screenRecordings: 3
        case .notTranscribed: 5
        case .repeating(let key): after + (repeating.firstIndex { $0.id == key } ?? -100)
        }
        return sidebar.selectedRow == row
    }

    /// Of the toolbar, from the window's left edge.
    var toolbarItems: [CGRect] {
        views { String(describing: type(of: $0)).contains("ToolbarItemViewer") && !$0.isHidden && $0.bounds.width > 0 }
            .map { $0.convert($0.bounds, to: nil) }
    }

    /// AppKit has put some behind its ».
    var hidesToolbarItems: Bool { !views { String(describing: type(of: $0)).contains("ClippedItems") && !$0.isHidden }.isEmpty }

    func views(_ isWanted: (NSView) -> Bool) -> [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            if isWanted(view) { found.append(view) }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView?.superview { walk(content) }
        return found
    }

    /// Red, green, blue in the window server's picture; the point from the window's lower left corner.
    func color(at point: CGPoint) -> [Int] {
        guard let image = capture() else { return [] }
        let scale = CGFloat(image.width) / window.frame.width
        return Self.pixels(image, CGRect(x: point.x * scale, y: (window.frame.height - point.y) * scale, width: 1, height: 1))
    }

    /// The last ones of the toolbar. `glass`: how light most of it is, 0 to 1. `contrast`: between the darkest and the
    /// lightest inside it (WCAG: 4.5 can be read).
    func buttons(_ count: Int) -> [(glass: Double, contrast: Double)] {
        guard let image = capture() else { return [] }
        let scale = CGFloat(image.width) / window.frame.width
        return toolbarItems.sorted { $0.minX < $1.minX }.suffix(count).map { item in
            let inside = CGRect(x: item.minX + 12, y: window.frame.height - item.midY - 8, width: item.width - 24, height: 16)
            let pixels = Self.pixels(image, inside.applying(CGAffineTransform(scaleX: scale, y: scale)).integral)
            let light = stride(from: 0, to: pixels.count - 2, by: 3).map { i in
                zip(pixels[i..<i + 3], [0.2126, 0.7152, 0.0722]).reduce(0.0) { sum, part in
                    let value = Double(part.0) / 255
                    return sum + part.1 * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
                }
            }.sorted()
            guard let dark = light.first, let bright = light.last else { return (0, 0) }
            return (light[light.count / 2], (bright + 0.05) / (dark + 0.05))
        }
    }

    func row(fromTop y: CGFloat, x: ClosedRange<CGFloat>) -> [Int] {
        guard let image = capture() else { return [] }
        let scale = CGFloat(image.width) / window.frame.width
        return Self.pixels(image, CGRect(x: x.lowerBound * scale, y: y * scale, width: (x.upperBound - x.lowerBound) * scale, height: 1))
    }

    private static func pixels(_ image: CGImage, _ rect: CGRect) -> [Int] {
        guard let part = image.cropping(to: rect) else { return [] }
        var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
        CGContext(data: &bytes, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
            .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        return bytes.indices.filter { $0 % 4 != 3 }.map { Int(bytes[$0]) }
    }

    static func isClose(_ a: [Int], _ b: [Int], within: Int) -> Bool {
        !a.isEmpty && a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= within }
    }
}
