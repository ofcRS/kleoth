import AppKit
import KleothCore
import SwiftUI

/// The `window` script: what no test of the rules can see. First the app's own SwiftUI `Window`, below the desktop picture:
/// only there a window gets the size SwiftUI wants. Then the same views in a `DemoPage`, with mouse and keys, and pictures.
extension DemoDirector {
    func windowScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let board = ownClipboard() else { return }
        defer { board.releaseGlobally() }
        recording.userName = "Wren"
        let codex = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        recording.showInDemo(providerStatus: codex)
        await sidebarChecks(recording)
        guard failures.isEmpty else { return }
        await panelOverTheWindow()
        guard failures.isEmpty else { return }
        await windowChecks(recording, dictation, screen, codex)
        await windowPictures(recording, dictation, screen, codex)
    }

    func check(_ isTrue: Bool, _ what: String) {
        Self.report("\(isTrue ? "ok " : "BAD") \(what)")
        if !isTrue { failures.append(what) }
    }

    /// Up to `seconds` for something that takes a moment.
    func soon(_ what: String, within seconds: Double = 3, _ isTrue: () -> Bool) async {
        for _ in 0..<Int(seconds / 0.05) where !isTrue() { await hold(0.05) }
        check(isTrue(), what)
    }

    // MARK: - The app's own window

    private func sidebarChecks(_ recording: RecordingController) async {
        let main = MainWindow.shared, layout = WindowLayout.shared
        func open() async -> NSWindow? {
            DemoWindowApp.open?()
            for _ in 0..<60 where DemoWindowApp.window == nil { await hold(0.05) }
            await hold(1)
            return DemoWindowApp.window
        }
        guard var window = await open(), let screen = window.screen?.visibleFrame else { return failures.append("no window") }
        // Only here the list is older than the window's saved size, as after a start of the app.
        await rowChecks(recording)
        check(DemoWindowApp.firstWidth == 960, "macOS gives the window the size it had (\(DemoWindowApp.firstWidth))")
        check(window.frame.width == min(1_180, screen.width) && layout.columns.showsSidebar,
              "the first opening makes it wide enough for the sidebar, once (\(window.frame.width))")
        check(screen.insetBy(dx: -1, dy: -1).contains(window.frame), "and keeps it on the screen")

        func split() -> NSSplitView? {
            func find(_ view: NSView) -> NSSplitView? { view as? NSSplitView ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        /// A window that nobody sees is drawn when it is captured, and only then an animation goes on.
        func settle() async {
            for _ in 0..<20 {
                _ = Self.picture(of: window)
                await hold(0.05)
            }
        }
        /// The sidebar's button.
        func toggle() async {
            (split()?.delegate as? NSSplitViewController)?.toggleSidebar(nil)
            // Something is always read again: while the sidebar moves too.
            for _ in 0..<4 {
                await hold(0.05)
                MainWindow.shared.objectWillChange.send()
                RecordingController.shared?.objectWillChange.send()
            }
            await settle()
        }
        func size(_ width: CGFloat) async {
            window.setFrame(CGRect(x: screen.minX, y: screen.minY, width: width, height: 700), display: true)
            await settle()
        }
        func columns(_ hasSidebar: Bool, _ width: CGFloat, _ name: String) {
            let list = DemoWindowApp.table.flatMap(\.enclosingScrollView).map { $0.convert($0.bounds, to: nil) } ?? .zero
            let isThere = (split()?.delegate as? NSSplitViewController)?.splitViewItems.first?.isCollapsed == false
            check(isThere == hasSidebar && layout.columns.showsSidebar == hasSidebar && window.frame.width == width
                    && list.maxX == (hasSidebar ? WindowColumns.sidebar : 0) + layout.list && abs(layout.headerStart + layout.header.now + 14 - list.maxX) < 1.5,
                  "\(name): \(Int(window.frame.width)) wide, sidebar \(isThere), list \(Int(list.minX))+\(Int(list.width)), header \(Int(layout.headerStart))+\(Int(layout.header.now))")
        }
        await size(860)
        columns(false, 860, "860")
        await toggle()
        columns(true, 1_000, "the sidebar opened there")
        await toggle()
        columns(false, 1_000, "and closed")
        await toggle()
        let wide = min(1_440, screen.width)
        await size(wide)
        columns(true, wide, "wide")
        await toggle()
        columns(false, wide, "hidden by the user in a wide window")
        await size(760)
        await size(wide)
        columns(false, wide, "stays hidden")
        await size(960)
        window.close()
        await soon("closing it is noticed") { !main.isOpen }
        guard let again = await open() else { return failures.append("no window the second time") }
        window = again
        layout.opened(in: window)  // As the next start does.
        await hold(0.3)
        columns(false, 960, "opened again: hidden, and not made wider a second time")
        await size(wide)
        await toggle()
        columns(true, wide, "shown again")
        window.close()
        await soon("and closed for the rest of the script") { !main.isOpen }
    }

    /// A row that isn't as high as its content loses its last line.
    private func rowChecks(_ recording: RecordingController) async {
        let main = MainWindow.shared, layout = WindowLayout.shared, files = FileManager.default
        func rows(_ what: String) {
            let (wrong, count) = DemoRows.wrong(DemoWindowApp.table, covers!)
            check(wrong.isEmpty && count > 0, "\(what): \(count) rows as high as their content\(wrong.isEmpty ? "" : ", but not \(wrong.count): \(wrong.prefix(3))")")
        }
        await soon("the first opening reads the facts of the rows", within: 10) { main.facts.count == recording.recentMeetings.count }
        await hold(0.5)
        rows("the first opening")
        if let window = DemoWindowApp.window, let image = Self.picture(of: window) { add(NSBitmapImageRep(cgImage: image), window.frame.size, "the first opening") }
        for width in [260.0, 320, 420, WindowColumns.firstList] {
            layout.drag(list: width)
            await hold(0.3)
            rows("a list \(Int(width)) wide")
        }
        func summaries(from: String, to: String) async {
            for folder in recording.recentMeetings.map(\.directory) {
                try? files.moveItem(at: folder.appendingPathComponent(from), to: folder.appendingPathComponent(to))
            }
            main.readFacts()
            await hold(1)
        }
        func sentences() -> Int { main.facts.values.filter { $0.firstSentence != nil }.count }
        let all = sentences()
        await summaries(from: "summary.json", to: "summary.away")
        check(all > 0 && sentences() == 0, "the sentences go (\(all))")
        rows("without sentences")
        await summaries(from: "summary.away", to: "summary.json")
        check(sentences() == all, "and come back")
        rows("a sentence that comes later")
        DemoWindowApp.table.map { $0.scrollRowToVisible($0.numberOfRows - 1) }
        await hold(0.5)
        rows("the end of the list")
        DemoWindowApp.table?.scrollRowToVisible(0)
        await hold(0.5)
        rows("the top again")
    }

    // MARK: - Used

    private func windowChecks(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ codex: ProviderStatus
    ) async {
        let main = MainWindow.shared, layout = WindowLayout.shared, questions = WindowQuestions.shared
        let size = CGSize(width: 1_180, height: 780)
        var window = await windowPage(recording, dictation, screen, size)
        func all() -> [RecentMeeting] { recording.recentMeetings }
        func named(_ title: String) -> RecentMeeting { all().first { $0.title == title }! }
        func selected() -> [String] { all().filter { main.selection.ids.contains($0.id) }.map(\.title) }
        func field() -> NSTextView? { (window.window.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }
        func words() -> String { window.lines(all: true).map(\.text).joined(separator: " | ") }
        await soon("the facts of the rows are read", within: 10) { main.facts.count == all().count }
        await wholeTranscript("the newest")

        // MARK: Opening

        let newest = all()[0], count = all().count
        check(main.section == .meetings && main.selection.ids == [newest.id] && MeetingPageModel.shown?.content.metadata?.title == newest.title,
              "it opens on the newest meeting (\(newest.title))")
        check(main.rows.count == count && window.table?.numberOfRows == count + MeetingList.days(main.all).count, "with every meeting in the list")
        add(window, "opened")

        // MARK: Widths

        // One with a cover, scrolled down to the slim bar, and one at rest.
        for (title, isDown) in [("Lighthouse relaunch", false), ("An hour about the light", true)] {
            main.pick([named(title).id])
            await hold(0.4)
            await wholeTranscript(title)
            guard let page = MeetingPageModel.shown?.scroll else { return failures.append("no page") }
            if isDown { window.scroll(to: page.place.height + 400) }
            var wrong: [String] = []
            let widths = stride(from: 1_440.0, through: 760, by: -20) + [1_440, 760, 1_180]
            for width in widths {
                window.resize(to: CGSize(width: width, height: 780))
                await hold(0.25)
                // The toolbar can come a moment later in a window that nobody sees.
                for _ in 0..<20 where width - (window.toolbarItems.map(\.maxX).max() ?? 0) > 12 || window.hidesToolbarItems { _ = window.capture(); await hold(0.05) }
                let list = window.list.map { $0.convert($0.bounds, to: nil) } ?? .zero, right = window.toolbarItems.map(\.maxX).max() ?? 0
                let columns = WindowColumns(window: width, isHiddenByUser: false)
                func bad(_ what: String) { wrong.append("\(Int(width)): \(what)") }
                if layout.columns != columns || list.maxX != (columns.showsSidebar ? WindowColumns.sidebar : 0) + layout.list { bad("list to \(list.maxX)") }
                if abs(page.width - (width - list.maxX - 1)) > 1.5 { bad("page \(page.width)") }
                if width - right > 12 || window.hidesToolbarItems { bad("Copy ends at \(right)") }
                if !isDown, page.offset != page.rest { bad("the page is at \(page.offset ?? -1)") }
                if isDown, !page.bar.isShown { bad("no slim bar") }
                if abs(layout.headerStart + layout.header.now + 14 - list.maxX) > 1.5 { bad("header ends at \(layout.headerStart + layout.header.now), list at \(list.maxX)") }
            }
            check(wrong.isEmpty, "\(title): \(widths.count) widths\(wrong.isEmpty ? "" : ": \(wrong.count) wrong, \(wrong.prefix(4))")")
        }
        // Dragged as far as it goes, then a window without the room.
        layout.drag(list: 420)
        await hold(0.3)
        check(layout.list == 420 && window.list.map { $0.convert($0.bounds, to: nil).maxX } == WindowColumns.sidebar + 420, "the list gets wider")
        window.resize(to: CGSize(width: 1_000, height: 780))
        await hold(0.4)
        check(layout.list < 420 && 1_000 - WindowColumns.sidebar - layout.list >= WindowColumns.page, "and gives way to the page (\(layout.list))")
        window.resize(to: size)
        await hold(0.3)
        check(layout.list == 420, "and comes back")
        layout.drag(list: WindowColumns.firstList)

        // MARK: Links

        let harbour = named("Harbour office call"), film = screen.recordings.first
        for isOpen in [true, false] {
            for (name, target) in [("a meeting", MainWindow.Target.meeting(harbour.id)), ("Meetings", .meetings), ("Dictations", .dictations),
                                   ("Screen recordings", .screenRecordings), ("a recording", .screenRecording(film?.id ?? "")), ("the same meeting", .meeting(harbour.id))] {
                let how = isOpen ? "with a search on Dictations" : "with the window closed"
                main.enter(.meetings)
                main.showFound("nothing has these words", [])
                main.setOnlyForYou(true)
                if isOpen { main.enter(.dictations) } else { window.close(); await hold(0.4) }
                let requests = main.requests
                main.show(target)
                check(main.requests == requests + 1, "\(name), \(how): asks for the window")
                if !isOpen { window = await windowPage(recording, dictation, screen, size) }
                await window.settleGlass()
                check(window.sidebarSelects, "\(name), \(how): the sidebar shows the section")
                switch target {
                case .meeting:
                    await soon("\(name), \(how): the list has the keys") { window.table != nil && window.window.firstResponder === window.table }
                    check(main.section == .meetings && main.selection.ids == [harbour.id] && main.search.isEmpty && !main.isOnlyForYou
                            && MeetingPageModel.shown?.content.metadata?.title == harbour.title, "\(name), \(how): its row and its page")
                    let row = window.table?.selectedRow ?? -1
                    check(row > 0 && window.table!.visibleRect.intersects(window.table!.rect(ofRow: row)), "\(name), \(how): the row is in sight")
                case .meetings: check(main.section == .meetings, "\(name), \(how)")
                case .dictations: check(main.section == .dictations, "\(name), \(how)")
                case .screenRecordings: check(main.section == .screenRecordings && main.selectedRecording == film?.id, "\(name), \(how)")
                case .screenRecording(let id): check(main.section == .screenRecordings && main.selectedRecording == id, "\(name), \(how)")
                }
            }
        }

        // From the end of the list. A row that comes from above stops under the day's name, not half behind it.
        func place(of id: String) -> Int {
            // As the table counts: every day has a row of its own.
            MeetingList.days(main.rows).flatMap { [nil] + $0.meetings.map { $0.id as String? } }.firstIndex(of: id) ?? -1
        }
        var behind: [Int] = []
        for id in main.rows.prefix(9).map(\.id) {
            window.table.map { $0.scrollRowToVisible($0.numberOfRows - 1) }
            await hold(0.3)
            main.show(.meeting(id))
            await hold(0.4)
            guard let table = window.table else { return failures.append("no list") }
            let row = table.rect(ofRow: place(of: id)), sight = table.visibleRect
            if row.minY < sight.minY + table.rect(ofRow: 0).height - 1 || row.maxY > sight.maxY + 1 { behind.append(place(of: id)) }
        }
        check(behind.isEmpty, "a link from further down: the row is clear of the day's name (\(behind))")
        await window.press(.down)
        check(main.selection.ids == [main.rows[9].id], "and an arrow key goes on from there (\(main.rows.firstIndex { main.selection.ids.contains($0.id) } ?? -1), row \(window.table?.selectedRow ?? -1))")
        main.show(.meeting(harbour.id))

        // MARK: Selection

        main.show(.meetings)
        await hold(0.3)
        recording.loadRecentMeetings()
        await hold(0.3)
        check(main.selection.ids == [harbour.id], "a reload keeps the selection")
        let row = { (title: String) in main.rows.first { $0.title == title }.map { place(of: $0.id) } ?? -1 }
        window.table?.scrollRowToVisible(0)
        await hold(0.3)
        for (title, keys) in [("Call with Ines", NSEvent.ModifierFlags()), ("Paint for the winter", .command), (newest.title, .command)] {
            guard let point = await window.point(inRow: row(title)) else { return failures.append("no row to click") }
            await window.click(point, keys)
        }
        check(Set(selected()) == ["Call with Ines", "Paint for the winter", newest.title], "Command-clicks take three (\(selected()), list at \(window.table?.visibleRect.minY ?? -1))")
        check(words().contains("3 meetings"), "and the page says so")
        let menu = await window.menu(ofRow: row("Call with Ines"))
        check(menu.contains("Show in Finder") && menu.contains("Move 3 to Trash"), "the menu is about them (\(menu))")
        // A folder that goes, as Move to Trash takes it.
        func away(_ meeting: RecentMeeting, _ body: () async -> Void) async {
            let hidden = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.moveItem(at: meeting.directory, to: hidden)
                recording.loadRecentMeetings()
                await hold(0.5)
                await body()
                try FileManager.default.moveItem(at: hidden, to: meeting.directory)
            } catch { failures.append("folder not moved: \(error)") }
            recording.loadRecentMeetings()
            await hold(0.4)
        }
        await away(named("Call with Ines")) { check(Set(selected()) == ["Paint for the winter", newest.title], "one of them gone: the others stay") }
        main.pick([harbour.id])
        await hold(0.3)
        await away(harbour) { check(main.selection.ids == [newest.id], "the selected one gone: the newest") }
        main.pick([])
        await hold(0.4)
        check(words().contains(WindowText.selectMeeting), "cleared by hand: Select a meeting")
        await away(named("Paint for the winter")) { check(main.selection.ids.isEmpty, "and stays cleared") }
        main.pick([newest.id])

        // Another section and back, a row far down.
        main.pick([named("Rope and buoys").id])
        main.enter(.dictations)
        await hold(0.5)
        main.enter(.meetings)
        await hold(0.6)
        let far = window.table?.selectedRow ?? -1
        check(selected() == ["Rope and buoys"] && far > 0 && window.table!.visibleRect.intersects(window.table!.rect(ofRow: far)), "back from Dictations: the same row, in sight")

        // The sidebar by hand.
        if let point = window.lines(all: true).first(where: { $0.text.contains("Dictations") && $0.frame.minX < 200 })?.frame {
            await window.click(CGPoint(x: point.midX, y: point.midY))
            check(main.section == .dictations, "a click in the sidebar")
        } else { check(false, "Dictations stands in the sidebar") }
        main.enter(.meetings)
        await hold(0.4)

        // MARK: Titles typed in the list

        func directory(_ meeting: RecentMeeting) -> URL { meeting.directory }
        func saved(_ meeting: RecentMeeting) -> String? { try? MeetingStore(baseDir: meeting.directory).loadMetadata(in: meeting.directory).title }
        func type(_ title: String, in meeting: RecentMeeting) async -> Bool {
            main.rename(all().first { $0.id == meeting.id }!)
            for _ in 0..<40 where field() == nil { await hold(0.05) }
            guard let field = field(), main.renaming == meeting.id else { check(false, "a field for \(title) (\(main.renaming == meeting.id), \(String(describing: window.window.firstResponder)))"); return false }
            field.insertText(title, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
            return true
        }
        let call = named("Call with Ines"), path = call.directory.standardizedFileURL.path
        guard await type("Kept by Escape", in: call) else { return }
        recording.loadRecentMeetings()
        main.readFacts()
        await hold(1)
        check(field()?.string == "Kept by Escape", "a list that is read again leaves the field alone")
        await window.press(.escape)
        check(saved(call) == "Call with Ines" && main.renaming == nil, "Escape keeps the old title")
        guard await type("By Return", in: call) else { return }
        await window.press(.enter)
        check(saved(call) == "By Return" && main.renaming == nil, "Return saves")
        for (name, leave) in [("another row", { main.pick([harbour.id]) }), ("another section", { main.enter(.dictations) }),
                              ("a link", { main.show(.meeting(harbour.id)) })] as [(String, () -> Void)] {
            guard await type("By \(name)", in: call) else { return }
            leave()
            await soon("\(name) saves the title") { saved(call) == "By \(name)" && main.renaming == nil }
            main.enter(.meetings)
            await hold(0.4)
            await window.settleGlass()
        }
        guard await type("By closing", in: call) else { return }
        window.close()
        await soon("closing the window saves the title") { saved(call) == "By closing" }
        window = await windowPage(recording, dictation, screen, size)

        let engine = HeldTranscriber()
        recording.demoTranscriber = engine
        guard await type("When a job starts", in: call) else { return }
        await recording.transcribeOnDevice(all().first { $0.id == call.id }!)
        check(saved(call) == "When a job starts", "a job that starts saves what is typed first")
        await soon("the job runs") { engine.state == .running }
        await soon("and the field is gone") { main.renaming == nil }
        main.rename(all().first { $0.id == call.id }!)
        check(main.renaming == nil, "no new field while it runs")
        engine.state = .stopped
        await soon("the job ends") { !recording.isProcessingMeeting(call.directory) }
        recording.showInDemo(providerStatus: codex)
        // Refused for another reason: the folder can't be written.
        let files = FileManager.default
        guard await type("With a full disk", in: call) else { return }
        try? files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: call.directory.path)
        await window.press(.enter)
        check(field()?.string == "With a full disk" && main.title.refusal != nil, "a title that can't be saved stays in the field, with the reason (\(main.title.refusal ?? "none"))")
        main.pick([harbour.id])
        await hold(0.4)
        check(recording.waitingTitles[path]?.title == "With a full disk", "left there, it is kept")
        check(words().contains("With a full disk"), "and still shown in its row")
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: call.directory.path)
        recording.writeWaitingTitles()
        await soon("and written when it can be") { saved(call) == "With a full disk" && recording.waitingTitles.isEmpty }
        main.rename(all().first { $0.id == call.id }!)
        await hold(0.3)
        main.title.type("Call with Ines")
        main.title.save()
        await hold(0.3)

        // MARK: The filter

        main.setOnlyForYou(true)
        await hold(0.5)
        let mine = main.rows.map(\.title)
        check(mine == ["Harbour weekly", "Смета на второй маяк", "Harbour weekly"], "Only with Tasks for You: mine, of 30 days, nobody's left out (\(mine))")
        check(selected() == ["Harbour weekly"], "and the newest of them is open")
        await wholeTranscript("the weekly")
        MeetingTicksModel.savesInDemo = true
        let ticked = await window.click(on: "Send the timetable")
        await soon("a task done on the page takes its meeting out of the list", within: 5) { ticked && main.rows.count == 2 }
        check(selected() == ["Harbour weekly"] && main.selection.ids == [newest.id], "and its page stays")
        MeetingTicksModel.savesInDemo = false
        main.showFound("маяк", ["none"])
        main.setOnlyForYou(true)
        await hold(0.5)
        check(main.rows.map(\.title) == ["Смета на второй маяк"], "what was found and the filter work together")
        main.showFound("nothing has these words", [])
        await soon("nothing found is said", within: 6) { words().contains("No meeting has") }
        main.setOnlyForYou(true)
        main.enter(.notTranscribed)
        check(!main.search.isEmpty && !main.isOnlyForYou, "Not transcribed keeps what was found and clears the filter")
        main.clearFound()
        await hold(0.4)

        // MARK: Not transcribed and repeating

        let waiting = main.all.filter { !$0.isTranscribed }
        check(main.rows.count == waiting.count && words().contains("Transcribe All \(waiting.count)"), "Not transcribed: \(waiting.count) rows, all in the button")
        let groups = MeetingList.repeating(main.all)
        check(groups.map(\.title) == ["Harbour weekly", "Volunteers and the open day"], "two groups repeat (\(groups.map { "\($0.title) \($0.count)" }))")
        main.enter(.repeating(groups[0].id))
        await hold(0.4)
        check(main.rows.count == 3 && Set(main.rows.map(\.title)) == ["Harbour weekly"], "a group has its meetings")
        await away(all().last { $0.title == "Harbour weekly" }!) { check(main.section == .meetings, "a group under three leads back to Meetings") }

        // MARK: Transcribe All

        func answer(_ title: String) async -> Bool {
            for _ in 0..<60 where window.window.attachedSheet == nil { await hold(0.05) }
            await hold(0.4)
            func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
            guard let sheet = window.window.attachedSheet, let button = sheet.contentView.map(buttons)?.first(where: { $0.title == title }) else {
                check(false, "a question with \(title)")
                return false
            }
            button.performClick(nil)
            for _ in 0..<60 where window.window.attachedSheet != nil { await hold(0.05) }
            return true
        }
        func working() -> [String] { all().filter { recording.isProcessingMeeting($0.directory) }.map(\.id) }
        main.showFound("winter", [])
        main.enter(.notTranscribed)
        await hold(0.5)
        let shown = main.rows.map(\.id)
        check(shown.count > 1 && shown.count < waiting.count, "what was found leaves some (\(shown.count))")
        guard await window.click(on: "Transcribe All", all: true) else { return failures.append("no Transcribe All to click") }
        await soon("it asks first") { questions.transcription?.meetings.map(\.id) == shown }
        check(questions.transcription?.message.contains("Codex") == true, "and names who gets the transcripts")
        guard await answer("Cancel") else { return }
        check(working().isEmpty && questions.transcription == nil, "Cancel starts nothing")
        main.clearFound()
        // Several selected, one of them with a transcript.
        main.enter(.meetings)
        let done = named("Rope and buoys"), chosen = all().filter { shown.contains($0.id) } + [done]
        let before = try? Data(contentsOf: done.directory.appendingPathComponent("transcript.json"))
        main.pick(Set(chosen.map(\.id)))
        await hold(0.5)
        engine.state = .waiting
        guard await window.click(on: "Transcribe \(shown.count)", all: true), await answer("Transcribe") else { return check(false, "Transcribe for several") }
        await soon("all of them wait", within: 6) { working().count == shown.count }
        check(Set(working()) == Set(shown), "the one with a transcript is left alone")
        await soon("the first one runs") { engine.state == .running }
        let states = shown.compactMap { id in all().first { $0.id == id } }.map { recording.condition(of: $0).rowText ?? "" }
        check(Set(states).count == 2, "one runs, the others wait (\(states))")
        for left in stride(from: shown.count - 1, through: 0, by: -1) {
            engine.state = .stopped
            await soon("\(left) left", within: 6) { working().count == left }
            if left > 0 { await soon("the next one runs") { engine.state == .running } }
        }
        check((try? Data(contentsOf: done.directory.appendingPathComponent("transcript.json"))) == before, "and its transcript is the same")
        // One is put away while another one's sound is finished. The marker of another Mac: that one is left alone.
        let first = all().first { $0.id == shown[0] }!, second = all().first { $0.id == shown[1] }!
        let trash = files.temporaryDirectory.appendingPathComponent(UUID().uuidString), marker = second.directory.appendingPathComponent(".recording")
        try? Data(#"{"host":"0000000000000000"}"#.utf8).write(to: marker)
        engine.state = .waiting
        var isAway = false
        let watch = recording.$processingPaths.sink { paths in
            guard !isAway, paths.contains(second.directory.standardizedFileURL.path) else { return }
            isAway = (try? files.moveItem(at: first.directory, to: trash)) != nil
        }
        recording.transcribeOnDevice([first, second], receiver: SummaryReceiver(.notSetUp, localServer: recording.settings.effectiveProviderSettings.localServerURL))
        await soon("a meeting goes while the next one is looked at") { isAway }
        await hold(0.6)
        check(working().isEmpty && !recording.isProcessingMeeting(first.directory) && !files.fileExists(atPath: first.directory.path), "it isn't transcribed")
        watch.cancel()
        engine.state = .stopped
        await soon("nothing runs") { recording.processingPaths.isEmpty }
        try? files.removeItem(at: marker)
        try? files.removeItem(at: first.directory)
        try? files.moveItem(at: trash, to: first.directory)
        recording.demoTranscriber = nil

        // MARK: A question that waits for the AI

        recording.showInDemo(providerStatus: nil)
        var isAnswered = false, asked = 0
        questions.loadStatus = { _ in while !isAnswered { try? await Task.sleep(for: .milliseconds(20)) } }
        let count2 = questions.$transcription.sink { if $0 != nil { asked += 1 } }
        let one = all().filter { $0.id == shown[0] }
        questions.transcribe(one, controller: recording)
        questions.transcribe(one, controller: recording)
        await hold(0.1)
        isAnswered = true
        await soon("it comes") { asked > 0 }
        await hold(0.3)
        check(asked == 1, "two clicks ask once (\(asked))")
        guard await answer("Cancel") else { return }
        isAnswered = false
        let another = all().filter { $0.id == shown[1] }
        questions.transcribe(one, controller: recording)
        questions.transcribe(another, controller: recording)
        await hold(0.1)
        isAnswered = true
        await soon("the question comes") { asked == 2 }
        check(questions.transcription?.meetings == another, "clicked on another selection meanwhile, it is about that one")
        guard await answer("Cancel") else { return }
        isAnswered = false
        questions.transcribe(one, controller: recording)
        await hold(0.1)
        questions.windowClosed()
        isAnswered = true
        await hold(0.3)
        check(asked == 2 && questions.transcription == nil, "closing the window takes it back")
        questions.transcribe(one, controller: recording)
        await soon("a click asks again") { asked == 3 }
        guard await answer("Cancel") else { return }
        count2.cancel()
        questions.loadStatus = { await $0.refreshProviderStatus() }
        recording.showInDemo(providerStatus: codex)

        await dictationChecks(window, dictation)

        // MARK: The folder goes

        main.show(.meeting(harbour.id))
        await hold(0.5)
        let folder = recording.settings.outputDir, elsewhere = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")
        do {
            try files.moveItem(at: folder, to: elsewhere)
            recording.loadRecentMeetings()
            await hold(0.5)
            check(words().contains("read the folder"), "a folder that can't be read is said")
            add(window, "folder can't be read")
            try files.moveItem(at: elsewhere, to: folder)
        } catch { failures.append("the folder was not moved: \(error)") }
        recording.loadRecentMeetings()
        await hold(0.6)
        check(main.selection.ids == [harbour.id] && MeetingPageModel.shown?.content.metadata?.title == harbour.title, "and back: the same meeting is open")
        // The disk goes while a title is typed.
        guard await type("On a missing disk", in: call) else { return }
        do {
            try files.moveItem(at: folder, to: elsewhere)
            main.title.leave()
            recording.writeWaitingTitles()
            check(recording.waitingTitles.values.map(\.title) == ["On a missing disk"], "a title typed while the folder goes is kept")
            try files.moveItem(at: elsewhere, to: folder)
            recording.writeWaitingTitles()
            check(saved(call) == "On a missing disk" && recording.waitingTitles.isEmpty, "and written when the folder is back")
            // Renamed on another Mac meanwhile.
            guard await type("Typed here", in: call) else { return }
            try files.moveItem(at: folder, to: elsewhere)
            main.title.leave()
            let moved = elsewhere.appendingPathComponent(call.directory.lastPathComponent)
            try MeetingStore(baseDir: elsewhere).renameMeeting(in: moved, to: "Named elsewhere")
            try files.moveItem(at: elsewhere, to: folder)
            recording.writeWaitingTitles()
            check(saved(call) == "Named elsewhere" && recording.waitingTitles.isEmpty, "a title given elsewhere meanwhile stays")
            main.show(.meeting(call.id))
            await soon("and the page says which title wasn't used") {
                recording.unusedTitles[path] == "Typed here" && words().contains("wasn't used")
            }
            add(window, "a title that wasn't used")
            recording.dismissUnusedTitle(at: call.directory)
            try MeetingStore(baseDir: folder).renameMeeting(in: call.directory, to: "Call with Ines")
            recording.loadRecentMeetings()
        } catch { failures.append("the folder was not moved: \(error)") }
        window.close()
    }

    private func dictationChecks(_ window: DemoPage, _ dictation: DictationController) async {
        let main = MainWindow.shared
        main.show(.dictations)
        await soon("the dictations are read") { main.dictations != nil }
        await hold(0.6)
        guard let all = main.dictations, all.count > 20, let table = window.table else { return failures.append("no dictations") }
        check(table.numberOfRows == all.count, "every dictation has a row (\(all.count))")
        // On the text, or on the time.
        func click(_ row: Int, _ modifiers: NSEvent.ModifierFlags = [], onText: Bool = true) async {
            guard let point = await window.point(inRow: row, x: onText ? table.frame.width / 2 : 190) else { return failures.append("no row \(row)") }
            await window.click(point, modifiers)
        }
        let rows = all.indices.filter { !all[$0].isPending }
        func isOpen(_ row: Int?, _ what: String) { check(main.openDictation == row.map { all[$0].id }, "\(what) (\(main.openDictation ?? "none"))") }
        await click(rows[1])
        isOpen(rows[1], "a click opens a dictation")
        await click(rows[1])
        isOpen(rows[1], "one on its text selects there")
        await click(rows[1], onText: false)
        isOpen(nil, "a second one closes it")
        await click(rows[1])
        isOpen(rows[1], "a third one opens it again")
        await click(rows[2])
        isOpen(rows[2], "another one takes its place")
        await click(rows[3], .command)
        isOpen(rows[2], "a Command-click opens nothing")
        check(main.selectedDictations.count == 2, "it selects")
        await click(rows[2])
        await click(rows[0])
        await click(rows[0], onText: false)
        isOpen(nil, "closed")
        await window.press(.down)
        await window.press(.down)
        isOpen(nil, "the arrow keys open nothing")
        guard let chosen = main.selectedDictations.first, let row = all.firstIndex(where: { $0.id == chosen }), row != rows[0] else {
            return check(false, "the arrow keys select (\(main.selectedDictations))")
        }
        await click(row)
        isOpen(row, "a click on the row they chose opens it")
        await window.press(.space)
        isOpen(nil, "Space closes it")
        await window.press(.space)
        isOpen(row, "and opens it")
        await window.copy()
        await soon("Command-C copies its text") { all[row].isPending || NSPasteboard.general.string(forType: .string) == DictationListing.text(all[row]) }
        main.dictationFilter = "budget"
        await hold(0.5)
        check(window.table?.numberOfRows ?? 0 < all.count && main.openDictation == all[row].id, "a filter opens nothing else")
        // Selected, and hidden by the filter.
        let hidden = all.first { !DictationListing.matching([$0], "budget").contains($0) }!, seen = DictationListing.matching(all, "budget")[0]
        main.selectedDictations = [hidden.id, seen.id]
        window.window.makeFirstResponder(window.table)
        await hold(0.3)
        await window.press(.delete)
        await soon("⌫ asks") { WindowQuestions.shared.dictations != nil }
        check(WindowQuestions.shared.dictations == [seen.id], "⌫ is about the rows shown (\(WindowQuestions.shared.dictations?.count ?? 0))")
        WindowQuestions.shared.dictations = nil
        main.selectedDictations = [hidden.id]
        await hold(0.5)
        await window.press(.delete)
        check(WindowQuestions.shared.dictations == nil, "with none of them shown it asks nothing")
        WindowQuestions.shared.dictations = nil
        main.dictationFilter = ""
        await hold(0.4)
        await click(rows[0])
        main.toggle(all[rows[0]].id)
        _ = try? await dictation.logStore.delete(ids: [all[rows[0]].id])
        main.readDictations()
        await soon("a deleted one goes") { main.dictations?.count == all.count - 1 }
        await hold(0.4)
        isOpen(nil, "and nothing opens in its place")
        check(main.selectedDictations.isEmpty, "nothing is selected in its place")
        let menu = await window.menu(ofRow: rows[1] - 1)
        check(menu.contains("Copy") && menu.contains("Show Day File in Finder") && menu.contains("Delete…"), "a dictation's menu (\(menu))")
    }

    // MARK: - Pictures

    private func windowPictures(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ codex: ProviderStatus
    ) async {
        let main = MainWindow.shared
        func named(_ title: String) -> RecentMeeting.ID { recording.recentMeetings.first { $0.title == title }?.id ?? "" }
        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 780), appearance)
            func shot(_ name: String) async {
                await hold(0.6)
                if main.section.listsMeetings, main.selection.ids.count == 1 { await wholeTranscript(name) }
                await window.settleGlass()
                if WindowLayout.shared.columns.showsSidebar { check(window.sidebarSelects, "\(look), \(name): the sidebar shows the section") }
                add(window, "\(look) · \(name) · \(Int(window.window.frame.width))")
            }
            await hold(1)
            for width in [760.0, 1_000, 1_180, 1_600] {
                window.resize(to: CGSize(width: width, height: width == 760 ? 520 : 780))
                main.show(.meeting(named("Where the new lens goes and who carries it up the stairs of the old tower")))
                await shot("meetings")
                main.show(.dictations)
                await hold(0.5)
                await shot("dictations")
                if width != 1_000 {
                    if let open = main.dictations?.first(where: { $0.replacedText != nil && !$0.usedRawFallback }), main.openDictation != open.id { main.toggle(open.id) } 
                    check(main.openDictation != nil, "\(look), \(Int(width)): one is open")
                    await shot("dictations, one open")
                    main.dictations?.first { $0.id == main.openDictation }.map { main.toggle($0.id) }
                    main.show(.screenRecordings)
                    await shot("screen recordings")
                }
            }
            window.resize(to: CGSize(width: 1_180, height: 780))
            main.show(.meetings)
            main.enter(.notTranscribed)
            await shot("not transcribed")
            main.enter(.meetings)
            main.setOnlyForYou(true)
            await shot("tasks for you")
            main.enter(.repeating("invented-weekly"))
            await shot("a repeating meeting")
            main.enter(.meetings)
            main.pick([named("Call with Ines"), named("Paint for the winter"), named("Harbour office call")])
            await shot("several selected")
            main.pick([])
            await shot("nothing selected")
            main.showFound("generator", [])
            main.pick([named("Generator check")])
            await hold(3)
            await shot("found")
            main.clearFound()
            recording.showInDemo(startFailure: "Could not start recording: the microphone is in use.", providerStatus: codex)
            await shot("a failed start")
            recording.showInDemo(providerStatus: codex)

            var empty = recording.settings
            let settings = empty
            empty.outputDir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-demo-empty-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: empty.outputDir, withIntermediateDirectories: true)
            recording.showInDemo(settings: empty, credentials: nil, providerStatus: codex)
            recording.loadRecentMeetings()
            await shot("no meetings")
            window.resize(to: CGSize(width: 760, height: 520))
            await shot("no meetings")
            recording.showInDemo(settings: settings, credentials: nil, providerStatus: codex)
            recording.loadRecentMeetings()
            window.close()
            await hold(0.3)
        }
    }
}

/// The app's window as a scene, for the `window` and `find` scripts alone. Below the desktop picture from its first moment.
struct DemoWindowApp: App {
    @NSApplicationDelegateAdaptor(DemoAppDelegate.self) private var delegate

    /// Of the window as macOS first gave it.
    @MainActor static var firstWidth: CGFloat = 0
    @MainActor static var open: (() -> Void)?
    @MainActor static weak var last: NSWindow?
    @MainActor static var window: NSWindow? { last.flatMap { $0.isVisible ? $0 : nil } }

    @MainActor static var table: NSTableView? {
        func find(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.identifier == ListMarker.identifier { return table }
            return view.subviews.lazy.compactMap(find).first
        }
        return window?.contentView.flatMap(find)
    }

    /// Before the app runs: the size and place an update finds, and no window over anything.
    @MainActor static func prepare() {
        UserDefaults.standard.set("100 100 960 640 0 0 1512 944 ", forKey: "NSWindow Frame \(MainWindow.id)")
        let order = #selector(NSWindow.order(_:relativeTo:))
        guard let method = class_getInstanceMethod(NSWindow.self, order) else { return }
        typealias Order = @convention(c) (NSWindow, Selector, NSWindow.OrderingMode, Int) -> Void
        let system = unsafeBitCast(method_getImplementation(method), to: Order.self)
        let below: @convention(block) (NSWindow, NSWindow.OrderingMode, Int) -> Void = { window, mode, other in
            MainActor.assumeIsolated {
                window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
                if window.identifier?.rawValue.hasPrefix(MainWindow.id) == true, mode != .out {
                    if firstWidth == 0 { firstWidth = window.frame.width }
                    last = window
                }
            }
            system(window, order, mode, other)
        }
        method_setImplementation(method, imp_implementationWithBlock(below))
    }

    var body: some Scene {
        Window(WindowText.title, id: MainWindow.id) { DemoWindowRoot() }
            .defaultSize(WindowColumns.first)
            .commands { WindowCommands() }
    }
}

struct DemoWindowRoot: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        DemoDirector.appWindow()
            .onAppear { DemoWindowApp.open = { openWindow(id: MainWindow.id) } }
    }
}
