import AppKit
import KleothCore
import SwiftUI

/// The `page` script: the meeting page used with mouse and keys in the real window, out of sight. What it
/// guards is what no test can: ticks and titles land in their own meeting, the reader's place is kept, a text field
/// keeps its keys, and following starts and stops. It writes: `make-app-demos.sh` gives it a copy of the meetings.
extension DemoDirector {
    func pageScript(_ recording: RecordingController, _ dictation: DictationController, _ screen: ScreenRecordingController) async {
        guard let meetings = meetingsByDay(recording, [5, 6, 13, 101, 113, 114]) else { return }
        let harbour = 6, cover = 5, hour = 113, threeHours = 114

        guard let board = ownClipboard() else { return }
        defer { board.releaseGlobally() }

        recording.userName = "Wren"
        let codex = SettingsState.status(summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: .failure(.noProvider))
        recording.showInDemo(providerStatus: codex)
        let window = await windowPage(recording, dictation, screen, CGSize(width: 1_100, height: 760))

        func check(_ isTrue: Bool, _ what: String) {
            Self.report("\(isTrue ? "ok " : "BAD") \(what)")
            if !isTrue { failures.append(what) }
        }
        /// Up to `seconds` for something that takes a moment.
        func soon(_ what: String, within seconds: Double = 3, _ isTrue: () -> Bool) async {
            for _ in 0..<Int(seconds / 0.05) where !isTrue() { await hold(0.05) }
            check(isTrue(), what)
        }
        func meeting(_ day: Int) -> RecentMeeting { recording.recentMeetings.first { $0.id == meetings[day]!.id } ?? meetings[day]! }
        func directory(_ day: Int) -> URL { meetings[day]!.directory }
        func choose(_ day: Int) { MainWindow.shared.pick([meetings[day]!.id]) }
        func open(_ day: Int) async -> MeetingPageModel? {
            choose(day)
            await hold(0.6)
            await wholeTranscript(meetings[day]!.title)
            guard let page = MeetingPageModel.shown, page.content.metadata?.title == meeting(day).title, window.scroll != nil else {
                failures.append("the page of \(meetings[day]!.title) did not open")
                return nil
            }
            return page
        }
        func offset() -> CGFloat { window.offset ?? -1 }
        func field() -> NSTextView? { (window.window.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }

        // MARK: Playing and following

        guard let page = await open(harbour) else { return }
        check(page.canPlay, "the sound is loaded")
        await window.press(.space)
        check(!page.player.isPlaying, "Space in the list doesn't play")
        guard await window.click(on: "0:34") else { return failures.append("no time to click") }
        await hold(0.5)
        check(page.player.isPlaying && page.player.clock.seconds >= 34, "a click on a time plays from there")
        check(page.scroll.isFollowing && offset() > 50, "and the page goes to the turn")
        // The second meeting of the window: SwiftUI's own focus worked only for the first.
        await window.press(.space)
        check(!page.player.isPlaying, "Space pauses")
        await window.press(.space)
        check(page.player.isPlaying, "Space plays")
        for (key, name) in [(DemoPage.Key.home, "Home"), (.pageDown, "Page Down"), (.down, "Down"), (.up, "Up"), (.end, "End"), (.pageUp, "Page Up")] {
            page.scroll.isFollowing = true
            await window.press(key)
            check(!page.scroll.isFollowing, "\(name) stops following")
        }
        page.scroll.isFollowing = true
        await window.turnWheel()
        check(!page.scroll.isFollowing, "the wheel stops following")
        // Quick ones are one start.
        await window.turnWheel(wait: 0.03)
        for notch in 2...4 {
            page.scroll.isFollowing = true
            await window.turnWheel(wait: 0.03)
            check(!page.scroll.isFollowing, "notch \(notch) of a quick turn too")
        }
        await hold(0.4)
        page.scroll.isFollowing = true
        page.scroll.show(turn: 3, isAnimated: true)
        await hold(0.6)
        check(page.scroll.isFollowing, "our own way to a turn doesn't")
        page.scroll.goToRest()
        await hold(0.3)
        await window.turnWheel(wait: 0.03)
        let from = offset()
        _ = page.scroll.scroll(by: .pageDown)
        let hands = page.scroll.timesByHand
        await window.turnWheel()
        await hold(0.3)
        check(page.scroll.timesByHand > hands && offset() < from + 400, "a notch ends the way a page further (\(offset() - from) pt)")
        await window.press(.space)
        await window.press(.home)
        let top = offset()
        await window.press(.space)
        await hold(0.4)
        check(page.player.isPlaying && !page.scroll.isFollowing && offset() == top, "Play above the transcript stays there")
        await window.press(.space)
        await window.press(.end)
        await window.press(.space)
        check(page.player.isPlaying && page.scroll.isFollowing, "Play beside the transcript follows")
        await window.press(.space)

        // MARK: The title and the keys of a text field

        await window.press(.home)
        await window.press(.copySummary)
        let copied = board.string(forType: .string) ?? ""
        check(copied.contains("## TL;DR") && !copied.contains("## Transcript"), "Shift-Command-C copies the summary alone")
        func edit(_ title: String, _ words: String) async -> NSTextView? {
            window.scroll(to: 0)
            // The first line of the summary: the title stands in the toolbar too.
            _ = await window.shows("Northwind Lighthouses relights")
            guard await window.click(on: words), let field = field() else {
                check(false, "a click on the title makes a field")
                return nil
            }
            check(field.selectedRange().length == (field.string as NSString).length, "a click on the title selects it")
            field.insertText(title, replacementRange: field.selectedRange())
            return field
        }
        guard let first = await edit("Harbour", "Harbour office call") else { return }
        let before = offset()
        await window.press(.space)
        await window.press(.down)
        check(first.string == "Harbour " && !page.player.isPlaying && offset() == before, "Space and Down in the title stay there")
        await window.press(.escape)
        check(meeting(harbour).title == "Harbour office call", "Escape keeps the old title")
        guard await edit("Harbour call", "Harbour office call") != nil else { return }
        await window.press(.enter)
        await soon("Return saves the title") { meeting(harbour).title == "Harbour call" }
        guard await edit("Harbour call two", "Harbour call") != nil else { return }
        choose(cover)
        await soon("a title typed is saved when another meeting is chosen") { meeting(harbour).title == "Harbour call two" }
        check(meeting(cover).title == "Lighthouse relaunch", "and in no other meeting")
        guard await open(harbour) != nil, await edit("Refused", "Harbour call two") != nil else { return }
        recording.showInDemo(work: [directory(harbour).standardizedFileURL.path: .transcribing], providerStatus: codex)
        await window.press(.enter)
        check(meeting(harbour).title == "Harbour call two" && field()?.string == "Refused", "a title is refused while a job runs, and what was typed stays")
        await window.press(.escape)
        recording.showInDemo(providerStatus: codex)
        await hold(0.6)

        // MARK: A title and a job

        let engine = HeldTranscriber(), harbourPath = directory(harbour).standardizedFileURL.path
        recording.demoTranscriber = engine
        func saved() -> String? { try? MeetingStore(baseDir: directory(harbour)).loadMetadata(in: directory(harbour)).title }
        guard await edit("Harbour call three", "Harbour call two") != nil else { return }
        check(saved() == "Harbour call two", "a title being typed is not saved yet")
        await recording.transcribeOnDevice(meeting(harbour))
        check(saved() == "Harbour call three" && recording.isProcessingMeeting(directory(harbour)), "a job that starts saves it first")
        await soon("the job runs") { engine.state == .running }
        guard let refused = field() else { return failures.append("the title's field is gone") }
        refused.insertText("Harbour call four", replacementRange: NSRange(location: 0, length: (refused.string as NSString).length))
        await window.press(.enter)
        check(saved() == "Harbour call three" && field()?.string == "Harbour call four", "a title is refused while the job runs")
        choose(cover)
        await soon("and kept when the page is left") { recording.waitingTitles[harbourPath]?.title == "Harbour call four" }
        check(saved() == "Harbour call three" && engine.state == .running, "not written while the job runs")
        // The summary's title.
        _ = try? MeetingStore(baseDir: directory(harbour)).renameMeeting(in: directory(harbour), to: "By the job")
        engine.state = .stopped
        await soon("and written when the job ends, over the title it gave") { !recording.isProcessingMeeting(directory(harbour)) && saved() == "Harbour call four" }
        recording.demoTranscriber = nil
        recording.showInDemo(providerStatus: codex)

        // MARK: Ticks

        MeetingTicksModel.savesInDemo = true
        defer { MeetingTicksModel.savesInDemo = false }
        let store = MeetingTaskStore()
        func ticked(_ day: Int) -> Set<String>? {
            guard case .done(let keys) = store.ticks(in: directory(day)) else { return nil }
            return keys
        }
        func shown() -> Set<String>? {
            guard case .done(let keys)? = MeetingPageModel.shown?.ticks.ticks else { return nil }
            return keys
        }
        guard let tasksPage = await open(harbour), let summary = tasksPage.content.summary.value, let old = ticked(harbour) else { return failures.append("no tasks") }
        let key = AfterMeetingReminders.itemKey(summary.actionItems[1]), coverTicks = ticked(cover)
        check(shown() == old && old.count == 2 && !old.contains(key), "the page shows the saved ticks")
        guard await window.click(on: "Order new filters") else { return failures.append("no task to tick") }
        check(shown() == old.union([key]), "a click ticks the task")
        choose(cover)    // while it is saved
        await soon("a tick is saved, also when another meeting is chosen at once") { ticked(harbour) == old.union([key]) }
        await hold(0.6)
        check(ticked(cover) == coverTicks && shown() == coverTicks, "and in no other meeting")
        guard await open(harbour) != nil else { return }
        check(shown() == old.union([key]), "the tick is there again")
        guard await window.click(on: "Order new filters") else { return failures.append("no task to untick") }
        await soon("a second click takes it away") { ticked(harbour) == old && shown() == old }
        let damaged = directory(101).appendingPathComponent(MeetingTaskStore.fileName), bytes = try? Data(contentsOf: damaged)
        guard await open(101) != nil, await window.click(on: "Order new filters") else { return failures.append("no page with unreadable ticks") }
        await hold(0.5)
        check(bytes != nil && (try? Data(contentsOf: damaged)) == bytes, "ticks that can't be read are not written over")

        // MARK: A time far down, while the page is still drawn

        choose(hour)
        var early: MeetingPageModel?
        for _ in 0..<600 where early == nil {
            await hold(0.01)
            if let page = MeetingPageModel.shown, page.content.metadata?.title == meetings[hour]!.title, page.canPlay,
               page.transcript?.value != nil { early = page }
        }
        guard let early, let turns = early.transcript?.value?.utterances else { return failures.append("no hour to click in") }
        early.play(from: 3_000)
        let turn = early.player.playing.index ?? 0, needed = TranscriptBlocks(turns: turns.count).needed(toShow: turn)
        check(early.player.isPlaying && turn > 600, "a click on a time far down plays at once")
        check(early.drawing.blocks < needed && offset() < 100, "before its turn is drawn (\(early.drawing.blocks) of \(needed) blocks)")
        // Silent, so that the turn after it doesn't bring the page there.
        early.togglePlaying()
        await soon("the page goes there when it is, not after all that is above") { early.drawing.blocks < needed && offset() > 1_000 }
        await hold(0.5)
        let there = await window.shows("Point \(turn + 1):")
        check(there, "to the turn that was clicked")

        // MARK: Reloading while reading

        guard let long = await open(hour) else { return }
        window.scroll(to: 9_000)
        await hold(0.4)
        let place = offset(), blocks = long.drawing.blocks
        recording.contentRevision &+= 1
        await hold(1)
        check(offset() == place && long.drawing.blocks == blocks, "a reload with nothing new moves nothing")
        do {
            try Data(#"{"names":{"speaker_0":"Wren","speaker_1":"Odile"}}"#.utf8)
                .write(to: directory(hour).appendingPathComponent("speakers.json"))
        } catch { failures.append("no new names written") }
        recording.contentRevision &+= 1
        await soon("new names are shown", within: 8) { long.transcript?.value?.utterances.contains { $0.speakerName == "Odile" } == true }
        await hold(1)
        check(abs(offset() - place) < 1 && long.drawing.blocks == blocks, "and the reader's place is kept")

        // MARK: Another meeting

        for gap in [0, 0.05, 0.2, 0.5] {
            guard let left = await open(hour) else { return }
            left.play(from: 100)
            check(left.player.isPlaying, "an hour plays")
            for day in [cover, threeHours, harbour] {
                choose(day)
                if gap > 0 { await hold(gap) }
            }
            await soon("\(gap) s: the sound left behind stops", within: 0.5) { !left.player.isPlaying && !left.player.isLoaded }
            await hold(1.5)
            let last = MeetingPageModel.shown, words = window.lines().map(\.text).joined(separator: " ")
            check(last?.transcript?.value?.utterances.count == 7 && last?.content.metadata?.title == meeting(harbour).title, "\(gap) s: the last meeting is there")
            check(words.contains("Harbour call four") && !words.contains("Point") && !words.contains("Lighthouse relaunch"), "\(gap) s: and no other one on screen")
            check(offset() == 0, "\(gap) s: at its top")
        }

        // macOS 26 crashes when the view that opened a sheet goes while it opens.
        let dialogs = WindowQuestions.shared
        for gap in [0, 0.05, 0.2, 0.45] {
            guard let transcript = await open(harbour)?.transcript?.value else { return failures.append("no transcript to name speakers in") }
            dialogs.renameSpeakers(of: transcript, in: directory(harbour), startingWith: "speaker_1")
            await hold(gap)
            choose(cover)
            await hold(0.9)
            check(window.window.attachedSheet != nil && dialogs.speakerNames?.directory == directory(harbour), "\(gap) s: the names sheet stays, for its meeting")
            dialogs.speakerNames = nil
            await soon("\(gap) s: and closes") { window.window.attachedSheet == nil }
        }
        add(window, "the window at the end")
        window.close()

        recording.showInDemo(providerStatus: codex)
        await coverChecks(recording, dictation, screen)
    }
}

extension DemoDirector {
    /// Another one in the place of the user's, for the rest of the run.
    func ownClipboard() -> NSPasteboard? {
        let board = NSPasteboard(name: .init("kleoth-demo-\(UUID().uuidString)"))
        let own: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }
        guard let general = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)) else {
            failures.append("no clipboard to put another in the place of")
            return nil
        }
        method_setImplementation(general, imp_implementationWithBlock(own))
        guard NSPasteboard.general === board else {
            failures.append("the clipboard is the user's")
            return nil
        }
        return board
    }
}

/// Waits for the script, then stops as a run cut short does: nothing is written, no AI is asked.
final class HeldTranscriber: Transcriber, @unchecked Sendable {
    enum State { case waiting, running, stopped }

    let usdPerHour = 0.0
    private let lock = NSLock()
    private var current = State.waiting
    var state: State {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
        state = .running
        while state == .running { try await Task.sleep(for: .milliseconds(20)) }
        throw CancellationError()
    }
}
