import AppKit
import KleothCore
import OSLog
import SwiftUI

/// The `find` script: the panel and ⌘F used in a `DemoPage`, and the pictures.
extension DemoDirector {
    func findScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let board = ownClipboard() else { return }
        defer { board.releaseGlobally() }
        recording.userName = "Wren"
        let codex = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        recording.showInDemo(providerStatus: codex)
        await panelChecks(recording, dictation, screen, codex)
        await pageFindChecks(recording, dictation, screen)
        await findPictures(recording, dictation, screen, codex)
    }

    // MARK: - Over the app's own window

    /// For the `window` script: only over a SwiftUI `Window` the toolbar is the system's.
    func panelOverTheWindow() async {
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

    // MARK: - What it finds, and its keys

    private func panelChecks(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ codex: ProviderStatus
    ) async {
        let main = MainWindow.shared, panel = FindPanel.shared, finder = MeetingFinder.shared
        let window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 780))
        func all() -> [RecentMeeting] { recording.recentMeetings }
        func named(_ title: String) -> RecentMeeting { all().first { $0.title == title }! }
        func field() -> NSTextView? { (window.window.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }
        func type(_ words: String) { field()?.insertText(words, replacementRange: NSRange(location: 0, length: (field()!.string as NSString).length)) }
        func words() -> String { window.lines(all: true).map(\.text).joined(separator: " | ") }
        func answered() async { for _ in 0..<200 where panel.state.isWaiting || panel.state.wantsLists { await hold(0.05) } }
        func listHasKeys() -> Bool { window.table != nil && window.window.firstResponder === window.table }
        await soon("the facts of the rows are read", within: 10) { main.facts.count == all().count && main.dictations != nil }

        panel.toggle()
        await hold(0.3)
        check(panel.state.sections.map(\.id) == [.latest, .actions] && panel.state.rows.count == 6, "nothing typed: the latest and Do")
        check(panel.state.chosenRow?.target == .meeting(all()[0].id), "Return would open the newest")

        // Composed by an input method: Russian, letter by letter.
        type("мая")
        field()?.setMarkedText("к", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 3, length: 0))
        await hold(0.1)
        let before = panel.state.chosen
        check(panel.text == "мая", "composed letters aren't searched (\(panel.text))")
        await window.press(.down)
        check(panel.isOpen && panel.state.chosen == before, "↓ belongs to the input method")
        await window.press(.escape)
        check(panel.isOpen && field()?.string == "мая" && field()?.hasMarkedText() == false, "Escape takes the composed letter away (\(field()?.string ?? "no field"))")
        type("маяк")
        await answered()
        check(panel.state.rows.contains { $0.text.text.contains("маяк") || $0.line?.text.contains("аяк") == true }, "Russian words are found")

        // Nothing found: Return starts no recording.
        type("zebrafinch")
        await answered()
        check(panel.state.note == .nothingFound("zebrafinch") && panel.state.chosen == nil, "nothing found, nothing chosen")
        await window.press(.enter)
        check(panel.isOpen && !recording.isRecording && recording.consentRequest == 0, "Return does nothing then")
        check(!leaked("zebrafinch"), "the words are in no log and no setting")

        // An answer that comes late.
        type("lens")
        await answered()
        finder.holdsAnswers = true
        type("generator")
        await hold(0.6)
        check(panel.state.isWaiting && panel.state.chosenRow?.isOlder != true, "while the next answer is awaited nothing older is chosen")
        type("ferry")
        finder.holdsAnswers = false
        await answered()
        check(panel.state.withEveryWord == expected("ferry", recording).folders, "an answer for other words changes nothing")

        // The list changes under it.
        type("harbour")
        await answered()
        let call = named("Harbour office call"), store = MeetingStore(baseDir: call.directory.deletingLastPathComponent())
        do { try store.renameMeeting(in: call.directory, to: "Harbour renamed") } catch { failures.append("not renamed: \(error)") }
        recording.loadRecentMeetings()
        await soon("a new title is in the panel") { panel.state.rows.contains { $0.text.text == "Harbour renamed" || $0.line?.text.contains("Harbour renamed") == true } }
        check(field()?.string == "harbour" && panel.isOpen, "a list that is read again leaves it the keys")
        do { try store.renameMeeting(in: call.directory, to: "Harbour office call") } catch { failures.append("not renamed: \(error)") }
        recording.loadRecentMeetings()
        await hold(0.6)
        await window.press(.escape)
        await soon("Escape: the list has the keys") { listHasKeys() }

        // Return pressed again before the page is there.
        panel.toggle()
        await hold(0.3)
        type("ferry")
        await answered()
        for _ in 0..<4 { await window.press(.enter, wait: 0.2) }
        check(!panel.isOpen && main.renaming == nil && field() == nil, "Return pressed twice opens it and renames nothing")
        await soon("and the list has the keys") { listHasKeys() }
        await hold(0.6)
        await window.press(.enter)
        check(main.renaming != nil, "Return later renames")
        await window.press(.escape)
        await hold(0.3)

        // A title that is being typed.
        main.rename(named("Call with Ines"))
        for _ in 0..<40 where field() == nil { await hold(0.05) }
        type("Named before Find")
        panel.toggle()
        await hold(0.3)
        await window.press(.init(characters: "x", code: 7))
        let ines = all().first { $0.directory.lastPathComponent == "meeting-2026-12-26-091500" || $0.title == "Named before Find" }!
        check(saved(ines) == "Named before Find" && main.renaming == nil && panel.text.hasSuffix("x"), "a title typed in the list is saved, and no letter goes into it (\(saved(ines) ?? "none"))")
        await window.press(.escape)
        await soon("and the list has the keys") { listHasKeys() }
        main.show(.meeting(ines.id))
        await hold(0.6)
        await wholeTranscript("the renamed one")
        if await window.click(on: "Named before Find") {
            await hold(0.3)
            type("Call with Ines")
            panel.toggle()
            await hold(0.4)
            check(saved(ines) == "Call with Ines" && field() != nil, "a title typed on the page too")
            await window.press(.escape)
            await hold(0.3)
            for title in ["Named at the quit", "Call with Ines"] {
                _ = await window.click(on: saved(ines) ?? "")
                await hold(0.3)
                type(title)
                main.saveTitlesAtQuit()
                check(saved(ines) == title, "and one in the page's field when Kleoth quits (\(saved(ines) ?? "none"))")
                await hold(0.3)
            }
        } else { check(false, "the title on the page can be clicked") }

        // A sheet comes first.
        WindowQuestions.shared.removal = [ines]
        await soon("a question is on the window") { window.window.attachedSheet != nil }
        await hold(0.3)
        panel.toggle()
        check(!panel.isOpen, "no panel over a question")
        WindowQuestions.shared.removal = nil
        await soon("it goes") { window.window.attachedSheet == nil }
        // A link closes it.
        panel.toggle()
        await hold(0.3)
        main.show(.dictations)
        check(!panel.isOpen && main.section == .dictations, "a link closes it")

        // Rows that are opened, from Dictations with a filter.
        main.dictationFilter = "budget"
        panel.toggle()
        await hold(0.3)
        type("third paragraph")
        await answered()
        guard let old = panel.state.sections.first(where: { $0.id == .dictations })?.rows.last, case .dictation(let id) = old.target else { return failures.append("no dictation found") }
        panel.open(old)
        await soon("a dictation is opened, and the filter that hid it is gone") { main.openDictation == id && main.dictationFilter.isEmpty && !panel.isOpen }
        await soon("in sight, with the keys in the list") { listHasKeys() && window.table!.selectedRow >= 0 && window.table!.visibleRect.intersects(window.table!.rect(ofRow: window.table!.selectedRow)) }
        panel.toggle()
        await hold(0.3)
        type("harbour")
        await answered()
        guard let film = panel.state.rows.first(where: { $0.group == .recordings }) else { return failures.append("no screen recording found") }
        panel.open(film)
        check(main.section == .screenRecordings && main.selectedRecording.map { film.target == .recording($0) } == true, "a screen recording is opened")

        // MARK: Show All: what the old field found

        for words in ["lens", "ferry", "2026-01", "mounts Thursday", "\"harbour office\"", "generat*", "маяк", "Ines pier", "volunteer", "zebrafinch"] {
            let old = expected(words, recording)
            panel.toggle()
            await hold(0.2)
            type(words)
            await answered()
            await hold(0.05)
            let counts = panel.state.sections.compactMap { if case .meetings(let count)? = $0.showAll { count } else { nil } }
            check(counts.count <= 1 && counts.first ?? 0 == (old.rows.count > 1 ? old.rows.count : 0), "\(words): Show All says \(counts), the old field found \(old.rows.count)")
            main.enter(.meetings)
            main.setOnlyForYou(true)
            panel.showAll(.meetings(old.rows.count))
            check(main.rows.map(\.id) == old.rows && !main.isOnlyForYou, "\(words): the list has them at once, without the other filter (\(main.rows.count))")
            await soon("\(words): with the same words under each", within: 8) { main.hits == old.hits }
            check(main.rows.map(\.id) == old.rows, "\(words): and still the same rows")
        }
        main.showFound("lens", expected("lens", recording).folders)
        let found = Set(main.rows.map(\.id))
        main.setOnlyForYou(true)
        check(Set(main.rows.map(\.id)).isSubset(of: found) && main.rows.count < found.count, "the filter for tasks narrows them")
        main.enter(.notTranscribed)
        check(main.search == "lens" && main.rows.allSatisfy { !$0.isTranscribed && found.contains($0.id) }, "in Not transcribed what was found stays")
        main.enter(.dictations)
        main.enter(.meetings)
        check(main.search == "lens" && main.rows.count == found.count, "and by way of Dictations")
        await hold(0.5)
        check(words().contains("Found: lens"), "the list says so")
        add(window, "the list with what was found")
        main.clearFound()
        await soon("✕: all are there, and the list has the keys") { main.rows.count == all().count && listHasKeys() }

        // Record a Meeting is chosen, and a shortcut starts one.
        panel.toggle()
        await hold(0.2)
        type("")
        await window.press(.up)
        for _ in 0..<7 { await window.press(.down, wait: 0.05) }
        check(panel.state.chosenRow?.target == .record, "Record a Meeting can be chosen")
        recording.showInDemo(recordingSince: Date(), providerStatus: codex)
        await soon("the row is Stop Recording") { panel.state.rows.contains { $0.target == .stop } }
        check(panel.state.chosen == nil, "and Return doesn't stop what just began")
        add(window, "while a meeting records")
        await window.press(.escape)
        recording.showInDemo(providerStatus: codex)
        window.close()
        await hold(0.3)
        check(!main.isOpen && !panel.isOpen && panel.text.isEmpty, "a closed window forgets the words")
    }

    /// As the field over the list worked: every meeting with all the words somewhere, and those with a part of it in title or date.
    private func expected(_ words: String, _ recording: RecordingController) -> (rows: [String], hits: [String: MeetingSearchHit], folders: Set<String>) {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-find-expected")
        let index = MeetingSearchIndex(library: MeetingLibrary(root: recording.settings.outputDir), cacheDirectory: cache)
        let response = index.search(words, options: MeetingSearchOptions(limit: 1_000, hitsPerMeeting: 1, snippetLength: 140))
        var hits: [String: MeetingSearchHit] = [:]
        for result in response.results where result.matchedTerms.count == response.terms.count {
            if let hit = result.hits.first { hits[result.id] = hit }
        }
        return (MeetingList.matching(MainWindow.shared.all, words, found: Set(hits.keys)).map(\.id), hits, Set(hits.keys))
    }

    private func saved(_ meeting: RecentMeeting) -> String? { try? MeetingStore(baseDir: meeting.directory).loadMetadata(in: meeting.directory).title }

    /// In this process's own log, or in its defaults.
    private func leaked(_ word: String) -> Bool {
        if "\(UserDefaults.standard.dictionaryRepresentation())".contains(word) { return true }
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier), let entries = try? store.getEntries() else {
            failures.append("the log can't be read")
            return false
        }
        var count = 0
        let isThere = entries.contains { count += 1; return $0.composedMessage.contains(word) }
        Self.report("\(count) entries of the log looked at")
        return isThere
    }

    // MARK: - On a page

    private func pageFindChecks(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let meetings = meetingsByDay(recording, [6, 113, 114, 115]) else { return }
        let main = MainWindow.shared, harbour = meetings[6]!, hour = meetings[115]!, plain = meetings[113]!, three = meetings[114]!
        // One turn with a long text, and a word at its end.
        do {
            let file = plain.directory.appendingPathComponent("transcript.json")
            var text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            guard let at = text.range(of: "\"mounts\"") else { return failures.append("no word to make long") }
            text.replaceSubrange(at, with: "\"mounts" + String(repeating: " and then the rope was carried up the stairs of the tower", count: 90) + " with a marlinspike\"")
            try Data(text.utf8).write(to: file)
        } catch { return failures.append("no long turn: \(error)") }

        let window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 780))
        func page() -> MeetingPageModel { MeetingPageModel.shown! }
        /// Read, drawn to its end, and the one before is gone.
        func open(_ meeting: RecentMeeting) async {
            main.show(.meeting(meeting.id))
            for _ in 0..<800 where MeetingPageModel.shown?.content.metadata?.title != meeting.title || !page().isWhole { await hold(0.05) }
            await hold(0.5)
        }
        func hit(_ point: Int, _ transcript: Transcript) -> PageFind.Hit {
            let turn = transcript.utterances[point - 1]
            return .init(kind: .transcript, speaker: turn.speakerName ?? turn.speakerId, start: turn.start, words: turn.text)
        }
        guard let long = MeetingPageContent.transcript(in: hour.directory).value, let longest = MeetingPageContent.transcript(in: three.directory).value else {
            return failures.append("no hour to look in")
        }
        let turns = HeldTurnWatch()

        // 2 s, or longer on a Mac that is busy: then an hour takes more than its usual 3.5 s too.
        var limit = 2.0
        for meeting in [hour, three] {
            await open(harbour)
            turns.start()
            let began = CACurrentMediaTime()
            main.show(.meeting(meeting.id))
            for _ in 0..<800 where page().content.metadata?.title != meeting.title || !page().isWhole { await hold(0.05) }
            let took = CACurrentMediaTime() - began
            if meeting.id == hour.id { limit = max(2, took * 0.6) }
            Self.report("\(meeting.title), opened from the list: \(String(format: "%.1f", took)) s, longest turn of the main loop \(Int(turns.longest * 1_000)) ms")
        }
        for (name, meeting, transcript, point, error) in [
            ("an hour, minute 52", hour, long, 700, 0.0), ("its last minute", hour, long, 795, 0), ("places 7 pt too high", hour, long, 700, 7),
            ("three hours, the last minute", three, longest, 2_390, 0),
        ] {
            await open(harbour)
            TranscriptDrawing.demoError = error
            turns.start()
            let began = CACurrentMediaTime()
            main.open(meeting.id, at: hit(point, transcript), words: "\"point \(point)\"")
            for _ in 0..<800 where (page().scroll.heldAt ?? -1) < 0 || page().content.metadata?.title != meeting.title || (page().scroll.heldAt ?? 9_999) > 760 { await hold(0.01) }
            let took = CACurrentMediaTime() - began, drawn = page().drawing.blocks, longest = turns.longest
            turns.forgetLongest()
            check(took < limit, "\(name): there after \(String(format: "%.2f", took)) s, \(drawn) blocks drawn")
            check(page().find.count == "1 of 1", "\(name): marked (\(page().find.count ?? "none"))")
            let start = transcript.utterances[point - 1].start ?? 0
            check(!page().player.isPlaying && abs(page().player.clock.seconds - start) < 0.1, "\(name): the player is there and silent (\(page().player.clock.seconds), \(start))")
            await wholeTranscript(name)
            let whole = turns.longest
            await hold(0.4)
            let places = turns.places, spread = (places.max() ?? 0) - (places.min() ?? 0)
            check(places.count > 3 && spread < 1, "\(name): it didn't move while the rest was drawn (\(places.count) frames, \(spread) pt)")
            check(await window.shows("Point \(point):"), "\(name): on the screen")
            let place = page().scroll.offset ?? 0, end = page().scroll.end
            page().find.marks.showsWholeOverview = true
            await hold(0.3)
            check(page().scroll.end > end + 10 && page().scroll.offset == place, "\(name): once all is drawn, a longer overview doesn't move the page (\(page().scroll.end - end) pt longer, \((page().scroll.offset ?? 0) - place) pt)")
            page().find.marks.showsWholeOverview = false
            await hold(0.3)
            if point == 700, error == 0 { add(window, "opened at a word") }
            Self.report("\(name): longest turn of the main loop \(Int(longest * 1_000)) ms until there, \(Int(whole * 1_000)) ms until all is drawn (\(String(format: "%.1f", CACurrentMediaTime() - began)) s)")
        }
        TranscriptDrawing.demoError = 0

        await window.press(.escape)
        check(!page().find.isOn, "Escape in the list closes the bar")

        // Another width, a cover's line and a state line while places are held.
        await open(harbour)
        // Just left: its old page may still be there.
        main.open(three.id, at: hit(2_000, longest), words: "point 2000")
        await soon("three hours, open") { page().content.metadata?.title == three.title && page().scroll.heldAt.map { (0..<760).contains($0) } ?? false }
        let blocks = page().drawing.blocks
        for width in [1_060.0, 1_180] {
            window.resize(to: CGSize(width: width, height: 780))
            await hold(0.4)
            check(await window.shows("Point 2000:") || window.find("Point 2000") != nil, "\(Int(width)) wide: the word is still there")
        }
        check(blocks < 40 && !page().isWhole, "while the rest is drawn (\(blocks), \(page().drawing.blocks))")
        let stood = page().scroll.heldAt ?? -1, text = page().scroll.shownTextY ?? 0
        recording.showInDemo(messages: [three.directory.standardizedFileURL.path: "Codex didn't answer."], providerStatus: recording.providerStatus)
        await hold(0.5)
        let moved = (page().scroll.heldAt ?? -1) - stood, line = (page().scroll.shownTextY ?? 0) - text
        check(line > 10 && abs(moved) < 1, "a state line over the text (\(line) pt) doesn't move it (\(moved) pt)")
        // By hand: not pulled back.
        await window.swipe(-600)
        await hold(0.3)
        let place = page().scroll.heldAt ?? 0
        await wholeTranscript("three hours")
        await hold(0.4)
        check(abs((page().scroll.heldAt ?? 0) - place) < 1, "scrolled by hand it stays where the reader is (\(place), \(page().scroll.heldAt ?? 0))")
        recording.showInDemo(providerStatus: recording.providerStatus)
        // Show All while the rest is drawn.
        await open(harbour)
        main.open(three.id, at: hit(2_000, longest), words: "point 2000")
        for _ in 0..<800 where page().content.metadata?.title != three.title || !(page().scroll.heldAt.map { (0..<760).contains($0) } ?? false) { await hold(0.01) }
        let was = page().scroll.offset ?? 0, top = page().scroll.heldAt ?? 0
        page().toggleOverview()
        await hold(0.2)
        check(!page().isWhole && (page().scroll.heldAt ?? 0) > top + 10 && abs((page().scroll.offset ?? 0) - was) < 1, "Show All meanwhile doesn't move the page (\((page().scroll.offset ?? 0) - was) pt)")
        // Scrolled away before the turn is drawn.
        await open(harbour)
        main.open(three.id, at: hit(2_000, longest), words: "point 2000")
        for _ in 0..<300 where page().content.metadata?.title != three.title || page().scroll.offset == nil { await hold(0.005) }
        await window.press(.home, wait: 0)
        _ = page().scroll.scroll(by: .home)
        await hold(1.5)
        check((page().scroll.offset ?? 99) <= page().scroll.rest + 1, "Home before it is there: the page isn't pulled away (\(page().scroll.offset ?? -1))")

        // MARK: The bar

        await open(harbour)
        page().takeKeys()
        PageCommands.shared.begin()
        await hold(0.3)
        check(hasField(window.window) && page().find.isOn, "⌘F: the field has the keys")
        func type(_ words: String) async {
            guard let field = window.window.firstResponder as? NSTextView, field.isEditable else { return failures.append("no field for \(words)") }
            field.insertText(words, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
            await hold(0.5)
        }
        await type("generator")
        let count = page().find.found?.matches.count ?? 0
        check(count > 3 && page().find.count == "1 of \(count)", "it counts (\(page().find.count ?? "none"))")
        add(window, "the bar over a page")
        await window.press(.enter)
        check(page().find.count == "2 of \(count)", "Return: the next")
        // The field asks AppKit's current event for ⇧, and a sent one isn't that.
        page().find.press(.shiftEnter)
        PageCommands.shared.step(-1)
        await hold(0.3)
        check(page().find.count == "\(count) of \(count)", "⇧⌘G goes around (\(page().find.count ?? "none"))")
        PageCommands.shared.step(1)
        check(page().find.count == "1 of \(count)", "and ⌘G back")
        // The overview's last paragraph.
        await type("last notice went")
        let places = page().find.found?.matches.map(\.place) ?? []
        check(places.contains(.overview), "words of the overview's end are found (\(places))")
        for _ in 0..<places.count where page().find.found?.currentMatch?.place != .overview { page().find.step(1); await hold(0.2) }
        await soon("and it is opened for them") { page().find.marks.showsWholeOverview && window.find("a week late") != nil }
        // Ines is the owner of a task, by the name the page shows.
        await type("Tomas")
        check(page().find.found?.matches.contains { if case .owner = $0.place { true } else { false } } == true, "a task's owner is marked")
        let kept = page().find.found?.currentMatch
        recording.contentRevision &+= 1
        await hold(0.8)
        check(page().find.found?.currentMatch == kept && page().find.isOn, "a page that is read again keeps the match")
        await window.press(.escape)
        check(!page().find.isOn && page().hasKeys, "Escape closes it, and the page has the keys")
        await hold(0.3)
        check(page().find.marks.found == nil && page().find.marks.blocks.isEmpty, "no mark is left")
        page().find.open(.init(kind: .actionItem, words: "Tomas: Order new filters"), words: "Tomas")
        await soon("a hit on an owner opens at the task") { page().find.found?.currentMatch.map { if case .owner = $0.place { true } else { false } } == true }
        await window.press(.escape)
        check(!page().find.isOn, "Escape on the page closes it")

        // An hour with a match in every other turn.
        await open(plain)
        page().takeKeys()
        PageCommands.shared.begin()
        await hold(0.3)
        turns.start()
        await type("generator")
        await hold(1.5)
        let marked = page().find.found?.matches.count ?? 0
        Self.report("\(marked) marks in an hour: longest turn of the main loop \(Int(turns.longest * 1_000)) ms")
        check(marked > 300, "an hour has many (\(marked))")
        // From the last turn around to the tasks and back: the page gets there each time.
        page().find.step(-1)
        await hold(0.6)
        let end = page().scroll.offset ?? 0
        page().find.step(1)
        await hold(0.6)
        check((page().scroll.offset ?? end) < 500, "around the end to the first match (\(page().scroll.offset ?? 0))")
        page().find.step(-1)
        await hold(0.6)
        check(end > 10_000 && page().scroll.offset == end, "and back to the last (\(end), \(page().scroll.offset ?? 0))")
        page().scroll.goToRest()
        page().find.type("\"point 790\"")
        page().find.contentChanged()
        await hold(0.6)
        check((page().scroll.offset ?? 0) > 10_000, "a page that is read again while it looks still goes there (\(page().scroll.offset ?? 0))")
        await type("generator")
        await hold(0.6)
        for _ in 0..<13 { page().find.step(1) }
        await hold(0.4)
        TranscriptBlock.timesDrawn = 0
        turns.start()
        await window.press(.enter)
        await hold(0.4)
        check((1...2).contains(TranscriptBlock.timesDrawn), "the next one draws only its blocks again (\(TranscriptBlock.timesDrawn))")
        Self.report("next: longest turn of the main loop \(Int(turns.longest * 1_000)) ms")
        // The first turn, whose words don't fit on the screen.
        await type("\"point 1\"")
        await hold(0.6)
        let first = page().scroll.offset ?? 0
        await type("marlinspike")
        await hold(0.6)
        let last = (page().scroll.offset ?? 0) - first
        check((900...1_100).contains(last), "a word at the end of a long turn is on the screen (\(last) pt further down)")
        add(window, "a word at the end of a long turn")
        // The player follows, then the next match.
        page().play(from: 100)
        check(page().scroll.isFollowing, "playing follows")
        PageCommands.shared.step(1)
        check(!page().scroll.isFollowing, "the next match ends it")
        page().player.pause()
        main.show(.meeting(harbour.id))
        await hold(0.6)
        check(!page().find.isOn, "another meeting ends finding")
        main.pick([harbour.id, plain.id])
        await hold(0.4)
        check(!PageCommands.shared.hasPage, "with several selected ⌘F is off")
        main.show(.dictations)
        await hold(0.4)
        check(!PageCommands.shared.hasPage, "and in Dictations")
        window.close()
        await hold(0.3)
    }

    // MARK: - Pictures

    private func findPictures(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ codex: ProviderStatus
    ) async {
        guard let meetings = meetingsByDay(recording, [5, 6, 115]) else { return }
        let main = MainWindow.shared, panel = FindPanel.shared
        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 780), appearance)
            func shot(_ name: String) async {
                await hold(0.4)
                await window.settleGlass()
                add(window, "\(look) · \(name) · \(Int(window.window.frame.width))")
            }
            func find(_ words: String, _ name: String) async {
                panel.type(words)
                for _ in 0..<200 where panel.state.isWaiting || panel.state.wantsLists { await hold(0.05) }
                await shot(name)
            }
            main.show(.meeting(meetings[115]!.id))
            await hold(0.6)
            await wholeTranscript("pictures")
            for (width, height) in [(760.0, 520.0), (1_180, 780), (1_600, 1_000)] {
                window.resize(to: CGSize(width: width, height: height))
                await hold(0.5)
                panel.toggle()
                await find("", "nothing typed")
                await find("harbour", "every group")
                await find("маяк", "Russian")
                await find("zebrafinch", "nothing found")
                panel.type("")
                panel.close()
                PageCommands.shared.begin()
                page()?.find.type("generator")
                await hold(0.6)
                await shot("the bar over the text")
                page()?.scroll.goToRest()
                await shot("the bar over a cover")
                page()?.closeFind()
            }
            window.resize(to: CGSize(width: 1_180, height: 780))
            panel.toggle()
            panel.type("lens")
            MeetingFinder.shared.showsReading = true
            MeetingFinder.shared.holdsAnswers = true
            await hold(0.5)
            await shot("reading the meetings")
            MeetingFinder.shared.holdsAnswers = false
            MeetingFinder.shared.showsReading = false
            panel.close()
            main.showFound("lens", expected("lens", recording).folders)
            await hold(1.5)
            await shot("found")
            window.resize(to: CGSize(width: 760, height: 520))
            await shot("found")
            window.resize(to: CGSize(width: 1_180, height: 780))
            main.clearFound()
            main.show(.dictations)
            panel.toggle()
            await find("budget", "over Dictations")
            if let row = panel.state.rows.first(where: { $0.group == .dictations }) { panel.open(row) }
            await shot("a dictation that was opened")
            window.close()
            await hold(0.3)
        }
        func page() -> MeetingPageModel? { MeetingPageModel.shown }
    }

    // MARK: -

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

/// Where the held turn is on the screen in every frame since it came into it, and how long the main loop was busy.
@MainActor private final class HeldTurnWatch {
    private(set) var places: [CGFloat] = []
    private(set) var longest: CFTimeInterval = 0
    private var began: CFTimeInterval?
    private var watches: [Any] = []

    init() {
        watches.append(BeforeCommit(order: 999) { [weak self] in self?.look() })
        let wakes = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.began = CACurrentMediaTime() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wakes, .commonModes)
        // After CoreAnimation's own.
        watches.append(BeforeCommit(order: 2_000) { [weak self] in
            guard let self, let began = self.began else { return }
            self.longest = max(self.longest, CACurrentMediaTime() - began)
            self.began = nil
        })
    }

    func start() {
        places = []
        longest = 0
    }

    func forgetLongest() { longest = 0 }

    private func look() {
        guard let page = MeetingPageModel.shown, !page.isWhole, let place = page.scroll.heldAt, !places.isEmpty || (0..<760).contains(place) else { return }
        places.append(place)
    }
}
