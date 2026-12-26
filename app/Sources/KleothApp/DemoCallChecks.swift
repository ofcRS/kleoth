import AppKit
import KleothCapture
import KleothCore
import SwiftUI

/// The `call` script: the call's page in the window, with a made-up recorder that sends the capture's events in the order of
/// `RecordingController.stop()`.
extension DemoDirector {
    func callScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        recording.userName = "Wren"
        guard !Self.isDisplayAsleep else { return failures.append("the display is asleep: nothing can be captured") }
        let provider = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        let main = MainWindow.shared, live = LiveCalls.shared, meter = CallMeter.shared, files = FileManager.default
        screen.showInDemo(.idle)
        recording.showInDemo(providerStatus: provider)
        live.showInDemo([])
        live.follow(recording)
        CallPageDemo.now = CallPageDemo(levels: Self.talking, before: 90, microphone: "MacBook Air Microphone")
        defer { CallPageDemo.now = nil }
        var window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 760))
        func words() -> String { window.lines(all: true).map(\.text).joined(separator: " | ") }
        func open() -> RecentMeeting? { recording.recentMeetings.first { main.selection.ids == [$0.id] } }
        /// What a click on the strip does, by a click.
        func openCall(_ why: String) async {
            await hold(0.3)
            let strip = window.lines(all: true).first { $0.text.contains("Recording") && $0.frame.minX > WindowColumns.sidebar }
            if let strip { await window.click(CGPoint(x: strip.frame.midX, y: strip.frame.midY)) }
            await hold(0.3)
            check(strip != nil && main.callOnPage != nil, why)
        }
        guard let old = recording.recentMeetings.first(where: { $0.title == "Generator check" }),
              let source = recording.recentMeetings.first(where: { $0.durationSecs != nil && !$0.isProcessed })?.directory ?? recording.recentMeetings.first?.directory
        else { return failures.append("the invented meetings") }

        var number = 0
        /// Starts one. Under another spelling of the same path, as the capture's folder can be.
        func start(_ title: String?, in parent: URL? = nil) -> (folder: URL, since: Date) {
            number += 1
            let name = "meeting-2026-12-26-1900\(number / 10)\(number % 10)", home = parent ?? recording.settings.outputDir
            let path = home.appendingPathComponent(name).path
            let folder = URL(fileURLWithPath: path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path.hasPrefix("/var/") ? "/private" + path : path, isDirectory: true)
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            let since = Date().addingTimeInterval(-1_105)
            recording.showInDemo(recordingSince: since, providerStatus: provider)
            live.handle(.started(since: since, directory: folder))
            if let title {
                var call = live.calls[0]
                call.app = "Zoom"
                call.event = CalendarEventFacts(title: title, participants: ["Ines", "Osric", "Pell"], start: since, end: since.addingTimeInterval(2_700))
                live.showInDemo([call] + live.calls.dropFirst())
            }
            return (folder, since)
        }
        /// Every page that was drawn meanwhile: never an empty one.
        func stop(_ call: (folder: URL, since: Date), _ title: String, saves: Bool = true, folderStays: Bool = true, during: (() async -> Void)? = nil) async -> [String] {
            var seen: [String] = [], last: Data?
            func look() {
                guard let image = window.capture(), let data = image.dataProvider?.data as Data?, data != last else { return }
                last = data
                let text = Self.recognizeLines(in: image).filter { $0.1.minX > 0.45 }.map(\.0).joined(separator: " | ")
                seen.append(text)
            }
            recording.showInDemo(work: [LiveCall.id(call.folder): .saving], providerStatus: provider)
            live.handle(.finalizing(directory: call.folder))
            for _ in 0..<8 { look(); await hold(0.025) }
            await during?()
            if folderStays {
                for file in ["meeting.m4a", "mic.m4a", "system.m4a"] {
                    try? files.copyItem(at: source.appendingPathComponent(file), to: call.folder.appendingPathComponent(file))
                }
                let meta = MeetingMetadata(title: title, date: "2026-12-26", startedAt: ISO8601DateFormatter().string(from: call.since), consentAcknowledged: true)
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                try? encoder.encode(meta).write(to: call.folder.appendingPathComponent("meta.json"))
            } else { try? files.removeItem(at: call.folder) }
            live.handle(saves ? .saved(directory: call.folder, seconds: 1_105, transcribing: false) : .stopFailed(message: "", directory: call.folder))
            recording.showInDemo(providerStatus: provider)
            for _ in 0..<16 { look(); await hold(0.025) }
            await hold(0.4)
            look()
            return seen
        }
        func neverEmpty(_ pages: [String], _ what: String) {
            let empty = pages.filter { !$0.contains("Saving") && !$0.contains("Harbour") && !$0.contains("Generator") && !$0.contains("Not transcribed") }
            check(pages.count > 1 && empty.isEmpty, "\(what): \(pages.count) different pictures, none empty (\(empty.first ?? ""))")
        }

        // MARK: The page

        main.show(.meeting(old.id))
        await hold(0.5)
        var call = start("Harbour timetable review")
        await hold(0.4)
        check(main.callOnPage == nil && open()?.id == old.id && words().contains("Recording"), "a call never opens its page by itself; the strip shows it")
        await openCall("a click on the strip opens it")
        check(window.table?.selectedRowIndexes.isEmpty == true, "no row is marked meanwhile")
        var text = words()
        for expected in ["Harbour timetable review", "Zoom", "Ines, Osric, Pell", "You", "Them", "Stop"] { check(text.contains(expected), "the page says “\(expected)”") }

        check(text.contains(/\b(18|19):\d\d/), "and the time")

        // Levels only while somebody can see them.
        func ticks(_ seconds: Double = 1) async -> Int {
            let before = meter.ticks
            await hold(seconds)
            return meter.ticks - before
        }
        /// The page looks again.
        func seen(_ isSeen: Bool?) async {
            CallPageDemo.now?.isSeen = isSeen
            recording.objectWillChange.send()
            await hold(0.3)
        }
        await seen(nil)
        let covered = window.window.occlusionState.contains(.visible)
        if covered { skip("no level is read below the desktop picture", because: "macOS says that this window can be seen") }
        else { let n = await ticks(); check(n == 0, "nobody can see the window: no level is read (\(n))") }
        await seen(true)
        var count = await ticks()
        check((7...11).contains(count), "seen: ten times a second (\(count))")
        let used = Self.mainThreadSeconds()
        await hold(10)
        print("demo: the main thread with the levels moving: \(String(format: "%.1f", (Self.mainThreadSeconds() - used) * 10)) % of one core (over 8: draw them another way)")
        let clock = ElapsedClock.ticks
        await hold(2.2)
        check(ElapsedClock.ticks > clock, "its clock runs")
        main.enter(.dictations)
        await hold(0.3)
        count = await ticks()
        check(count == 0, "in Dictations: none (\(count))")
        main.enter(.meetings)
        await hold(0.3)
        count = await ticks()
        check(main.callOnPage != nil && count > 6, "back in Meetings: the call's page again, and read again (\(count))")
        main.wantsKeys = true
        await hold(0.3)
        check(main.callOnPage != nil, "the keys come back to the list: the page stays")
        for _ in 0..<10 {
            window.close()
            await hold(0.1)
            window = await windowPage(recording, dictation, screen, CGSize(width: 1_180, height: 760))
        }
        count = await ticks()
        check(main.callOnPage == nil && count == 0, "closed and opened ten times: the page is gone and nothing is read (\(count))")
        await openCall("opened again")
        count = await ticks()
        check((7...11).contains(count), "and one reader, not ten (\(count))")

        // MARK: Closed, and closed again

        let store = LiveCheckRecordStore(meetingDir: call.folder)
        func answer(_ number: Int, _ text: String) {
            try? store.append(LiveCheckEntry(
                askedAt: "2026-12-26T15:40:00Z", number: number, windowStart: 0, windowEnd: Double(number) * 290, newFrom: 0, audioSeconds: 290, transcriptionCost: nil,
                transcriptionSeconds: nil, charactersSent: 10, agentSeconds: nil, exitStatus: 0, outcome: "answered", error: nil, answer: text, startedThread: number == 1, isRetry: false))
        }
        CallPageDemo.now?.readiness = .ready
        CallPageDemo.now?.lastTime = LastTime(date: Date().addingTimeInterval(-4 * 86_400), summary: "The first boat leaves at 6:40 from May on. Ines asks the ferry company about the evening boat.",
                                              openTasks: ["Pell: count the lamps", "Ask the ferry company about the evening boat"])
        main.pick([old.id])
        await hold(0.3)
        await openCall("over another meeting")
        await hold(0.4)
        text = words()
        check(text.contains("to check something") && text.contains("Last time"), "how to ask, and the last meeting's day")
        check(!text.contains("The first boat"), "the last meeting is closed")
        answer(1, "Say: The first boat leaves at 6:40.\n\nThe timetable of May says so.")
        answer(2, "Say: Eleven lamps are left.\n\nCounted on Friday.")
        answer(3, "Say: The evening boat is not decided.")
        main.pick([old.id])
        await hold(0.3)
        await openCall("and again")
        await soon("three answers, closed") { words().contains("3 answers") }
        check(!words().contains("Eleven lamps"), "none of their words")
        add(window, "light · call, everything closed")
        check(await window.click(on: "Checked during this call", all: true), "a click on the title")
        await hold(0.2)
        check(words().contains("Eleven lamps are left"), "opens the answers")
        check(await window.click(on: "Last time", all: true), "a click on Last time")
        await hold(0.2)
        text = words()
        check(text.contains("The first boat") && text.contains("count the lamps"), "opens the summary and the open tasks")
        add(window, "light · call, everything open")

        // MARK: After Stop

        var pages = await stop(call, "Harbour timetable review")
        check(open()?.title == "Harbour timetable review" && main.callOnPage == nil, "after Stop: the meeting's page (\(open()?.title ?? "none"))")
        check(pages.contains { $0.contains("Saving") }, "after “Saving…”")
        neverEmpty(pages, "Stop")
        add(window, "light · after Stop")
        let first = open()

        call = start("Lamp budget")
        await hold(0.3)
        await openCall("the next call")
        answerIn(call.folder)
        await hold(0.4)
        text = words()
        check(!text.contains("Eleven lamps") && !text.contains("The first boat") && text.contains("Last time"), "in the next call everything is closed again")

        // A click on the row that was open before: it isn't marked, so it opens.
        if main.rows.first?.id == first?.id, let point = await window.point(inRow: 1) {   // the day is row 0
            await window.click(point)
            check(main.callOnPage == nil && open()?.id == first?.id, "a click on a row opens that meeting, the one from before too")
        } else { check(false, "the row of the last meeting") }

        main.pick([old.id])
        _ = await stop(call, "Lamp budget")
        check(open()?.id == old.id && main.callOnPage == nil, "reading another meeting: it stays (\(open()?.title ?? "none"))")

        // From one call's page to the next one's.
        let saved = start("Harbour, the first")
        answerIn(saved.folder)
        await openCall("one with an answer")
        _ = await window.click(on: "Checked during this call", all: true)
        await hold(0.2)
        check(words().contains("Eleven lamps"), "its answer is open")
        live.handle(.finalizing(directory: saved.folder))
        call = start("Harbour, the second")
        answerIn(call.folder)
        await openCall("a new one while it is saved")
        await soon("the new one's answers are there") { words().contains("1 answer") && words().contains("Harbour, the second") }
        check(!words().contains("Eleven lamps"), "and closed")
        try? files.removeItem(at: saved.folder)
        live.handle(.stopFailed(message: "", directory: saved.folder))
        await hold(0.3)
        check(main.callOnPage == LiveCall.id(call.folder), "the end of the first changes nothing on the second's page")
        main.pick([old.id])
        _ = await stop(call, "Harbour, the second")

        call = start("Ferry and lighthouse")
        await openCall("a third call")
        _ = await stop(call, "Ferry and lighthouse") {
            main.pick([old.id])
            await self.hold(0.2)
        }
        check(open()?.id == old.id && main.callOnPage == nil, "left while it was saved: stays where the user went")

        call = start("Harbour office")
        await openCall("one that fails")
        pages = await stop(call, "Harbour office", saves: false)
        check(open()?.title == "Harbour office", "a stop that fails: the meeting's page (\(open()?.title ?? "none"))")
        neverEmpty(pages, "a failed stop")

        main.pick([old.id])
        call = start("Harbour lamps")
        await openCall("one that leaves nothing")
        _ = await stop(call, "", saves: false, folderStays: false)
        check(open()?.id == old.id && main.callOnPage == nil, "no folder left: the page from before (\(open()?.title ?? "none"))")

        call = start("Harbour lamps")
        await openCall("a stop that finds nothing recording")
        recording.showInDemo(providerStatus: provider)
        live.handle(.stopFailed(message: "Not recording.", directory: nil))
        await hold(0.4)
        check(open()?.id == old.id && main.callOnPage == nil && live.calls.isEmpty, "a stop without a folder ends the call page too")

        call = start("Harbour in Dictations")
        await openCall("one, then Dictations")
        main.enter(.dictations)
        _ = await stop(call, "Harbour in Dictations")
        check(main.section == .dictations, "in Dictations: stays there")
        main.enter(.meetings)
        await hold(0.3)
        check(main.callOnPage == nil && open()?.title == "Harbour in Dictations", "and its page is there on the way back (\(open()?.title ?? "none"))")

        // A title being typed keeps the keys, and so does the find panel.
        call = start("Harbour while typing")
        await openCall("one, and a title is typed")
        main.rename(old)
        func field() -> NSTextView? { (window.window.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }
        for _ in 0..<40 where field() == nil { await hold(0.05) }
        field()?.insertText("Generator check, again", replacementRange: NSRange(location: 0, length: field()?.string.utf16.count ?? 0))
        check(main.callOnPage != nil, "the call's page stays")
        _ = await stop(call, "Harbour while typing")
        check(field()?.string == "Generator check, again" && main.renaming == old.id, "the end of the call leaves the field its keys")
        await window.press(.escape)

        call = start("Harbour and the panel")
        await openCall("one, and the find panel")
        FindPanel.shared.toggle()
        await hold(0.4)
        let keys = window.window.firstResponder
        _ = await stop(call, "Harbour and the panel")
        check(FindPanel.shared.isOpen && window.window.firstResponder === keys && open()?.title == "Harbour and the panel", "the find panel stays open with the keys, the page changes behind it")
        FindPanel.shared.close()

        // Not in the meetings folder.
        let elsewhere = files.temporaryDirectory.appendingPathComponent("Calls of \(UUID().uuidString.prefix(4))", isDirectory: true)
        defer { try? files.removeItem(at: elsewhere) }
        call = start("Harbour from elsewhere", in: elsewhere)
        await openCall("one in another folder")
        pages = await stop(call, "Harbour from elsewhere")
        check(main.callOnPage != nil && words().contains("Saving"), "not listed: still “Saving…”")
        await hold(2.2)
        text = words()
        check(text.contains("not in your meetings folder") && text.contains("Show in Finder"), "after 2 s it says where it was saved")
        add(window, "light · call, saved elsewhere")
        try? files.moveItem(at: call.folder, to: recording.settings.outputDir.appendingPathComponent(call.folder.lastPathComponent))
        recording.loadRecentMeetings()
        await hold(0.5)
        check(main.callOnPage == nil && open()?.title == "Harbour from elsewhere", "moved home later: its page (\(open()?.title ?? "none"))")

        // MARK: What a click could not do

        let hidden = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? files.moveItem(at: old.directory, to: hidden)
        recording.deleteMeetings([old])
        try? files.moveItem(at: hidden, to: old.directory)
        recording.loadRecentMeetings()
        await hold(0.4)
        check(words().contains("Could not delete"), "a delete that failed is said over the list")
        recording.showInDemo(work: [LiveCall.id(old.directory): .transcribing], providerStatus: provider)
        for (name, act) in [("delete", { _ = recording.deleteMeetings([old]) }), ("Remove Transcription", { _ = recording.removeTranscriptions([old]) }),
                            ("speakers", { recording.rename(meetingDir: old.directory, map: SpeakerMap(names: [:])) })] as [(String, () -> Void)] {
            recording.windowMessage = nil
            act()
            await hold(0.2)
            check(words().contains(name == "speakers" ? "still transcribing" : "Skipped"), "\(name) while it is transcribed: said")
        }
        add(window, "light · over the list, skipped")
        recording.showInDemo(providerStatus: provider)
        if let line = window.lines(all: true).first(where: { $0.text.contains("transcribing") && $0.frame.minX > WindowColumns.sidebar })?.frame {
            await window.click(CGPoint(x: WindowColumns.sidebar + WindowLayout.shared.list - 22, y: line.midY))
        }
        await hold(0.2)
        check(recording.windowMessage == nil, "✕ takes it away")
        // A link has no page and no dialog: the window comes and says it.
        for (name, work, since, says) in [("while it is processed", [LiveCall.id(recording.recentMeetings[0].directory): MeetingWork.transcribing], nil, "being"),
                                          ("during a call", [:], Date(), "transcribed yet")] as [(String, [String: MeetingWork], Date?, String)] {
            recording.showInDemo(work: work, recordingSince: since, providerStatus: provider)
            recording.windowMessage = nil
            let requests = main.requests
            recording.handle(.summarizeLatest)
            await soon("summarize-latest \(name): the window says it") { words().contains(says) }
            check(main.requests == requests + 1, "summarize-latest \(name): and comes")
            add(window, "light · over the list, a link \(name)")
        }
        recording.windowMessage = nil
        recording.showInDemo(providerStatus: provider)
        window.close()
        await callPictures(recording, dictation, screen, provider, call.folder)
    }

    /// What the main thread has used of the processor. Call it there.
    private static func mainThreadSeconds() -> Double {
        var info = thread_basic_info(), size = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        let read = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &size) }
        }
        guard read == KERN_SUCCESS else { return .nan }
        return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
    }

    private func answerIn(_ folder: URL) {
        try? LiveCheckRecordStore(meetingDir: folder).append(LiveCheckEntry(
            askedAt: "2026-12-26T15:40:00Z", number: 1, windowStart: 0, windowEnd: 65, newFrom: 0, audioSeconds: 65, transcriptionCost: nil, transcriptionSeconds: nil,
            charactersSent: 10, agentSeconds: nil, exitStatus: 0, outcome: "answered", error: nil, answer: "Say: Eleven lamps are left.", startedThread: true, isRetry: false))
    }

    /// Two people in turn.
    static func talking(_ index: Int) -> AudioLevels {
        let time = Double(index) / 10, word = abs(sin(time * 7.3) * sin(time * 2.1 + 1))
        let isYou = Int(time / 3.2) % 2 == 0
        let you = isYou ? 0.02 + 0.2 * word : 0.0016 + 0.0004 * word
        let them = isYou ? 0.0004 + 0.0001 * word : 0.03 + 0.25 * word
        return AudioLevels(mic: you, system: them)
    }

    private func callPictures(
        _ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController, _ provider: ProviderStatus, _ folder: URL
    ) async {
        let main = MainWindow.shared, live = LiveCalls.shared, last = CallPageDemo.now?.lastTime
        let long = "Harbour timetable review with the ferry company, the lamp room and everyone who carries the lens up the stairs of the old tower"
        for (appearance, look) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let since = Date().addingTimeInterval(-1_105)
            recording.showInDemo(recordingSince: since, providerStatus: provider)
            CallPageDemo.now = CallPageDemo(levels: Self.talking, before: 90, isSeen: true, microphone: "MacBook Air Microphone")
            func shot(_ name: String, _ call: LiveCall, width: CGFloat = 1_180, clicks: [String] = []) async {
                live.showInDemo([call])
                main.pick([])
                let window = await windowPage(recording, dictation, screen, CGSize(width: width, height: width < 800 ? 520 : 760), appearance)
                live.showInDemo([call])
                main.open(call: call)
                await hold(0.8)
                for title in clicks { check(await window.click(on: title, all: true), "\(look), \(name): \(title) is there") }
                await hold(0.2)
                add(window, "\(look) · call, \(name)")
                window.close()
                await hold(0.2)
            }
            var call = demoCall(since: since, title: nil, app: nil)
            await shot("no calendar", call)
            CallPageDemo.now?.readiness = .ready
            await shot("Check that is ready", call)
            CallPageDemo.now?.levels = { AudioLevels(mic: 0, system: Self.talking($0).system) }
            CallPageDemo.now?.before = 600
            await shot("no sound", call)
            CallPageDemo.now?.levels = Self.talking
            CallPageDemo.now?.before = 90
            CallPageDemo.now?.lastTime = last
            call = LiveCall(folder: folder, since: since)
            call.app = "Zoom"
            call.event = demoCall(since: since).event
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if look == "light" { answerIn(folder) }
            await shot("everything closed", call)
            await shot("everything open", call, clicks: ["Checked during this call", "Last time"])
            CallPageDemo.now?.lastTime?.openTasks = []
            await shot("no open tasks", call, clicks: ["Last time"])
            await shot("the narrowest window", call, width: 760)
            await shot("wide", call, width: 1_600)
            call.event?.title = long
            call.event?.participants = ["Wilhelmina-Alexandrina", "Bartholomew-Constantine", "Ines", "Osric", "Pell"]
            await shot("the longest title", call, width: 760)
            call.isSaving = true
            call.event = demoCall(since: since).event
            recording.showInDemo(providerStatus: provider)
            await shot("saving", call)
        }
        live.showInDemo([])
    }
}
