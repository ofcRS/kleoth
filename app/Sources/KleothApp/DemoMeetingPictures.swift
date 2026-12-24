import AppKit
import KleothCore
import SwiftUI

/// The `pages` script's meeting page: every state whole at 660 pt, some narrow and wide, then the real window for the
/// player's glass, the edited title and three hours of transcript.
extension DemoDirector {
    func meetingPictures(
        _ meetings: [Int: RecentMeeting], _ look: String, _ appearance: NSAppearance.Name,
        codex: ProviderStatus, noAI: ProviderStatus, signedOut: ProviderStatus
    ) async {
        guard let recording = RecordingController.shared, let covers else { return failures.append("no controllers") }
        let after = AfterMeetingController.sharedInstance()
        let folder = DemoMode.outputDir
        let settings = recording.settings, credentials = recording.credentials

        func path(_ day: Int) -> String { directory(day).standardizedFileURL.path }
        func directory(_ day: Int) -> URL { meetings[day]!.directory }
        func view(_ day: Int) -> some View {
            // As listed now: a title given or a job started is in the list.
            MeetingDetailView(meeting: recording.recentMeetings.first { $0.id == meetings[day]!.id } ?? meetings[day]!)
                .environmentObject(recording).environmentObject(covers).environmentObject(after)
        }
        func draw(_ day: Int, _ caption: String, width: CGFloat = 660, change: (() -> Void)? = nil) async {
            await still(view(day), CGSize(width: width, height: 420), "\(look) · page, \(caption)\(width == 660 ? "" : ", \(Int(width))")",
                        appearance, wait: 0.4, keyWindow: true, isMeetingPage: true, change: change, grows: { _ in view(day) })
        }
        func small(_ content: some View, _ width: CGFloat, _ height: CGFloat, _ caption: String) async {
            await still(content.environmentObject(recording).environmentObject(covers), CGSize(width: width, height: height),
                        "\(look) · \(caption)", appearance, wait: 0.3)
        }
        /// An AI, and what is on in Settings.
        func show(_ state: SettingsState) {
            recording.showInDemo(settings: state.settings, credentials: state.credentials, providerStatus: state.status)
            after.showInDemo(settings: state.settings.afterMeeting, liveCheck: state.settings.liveCheck, remindersAccess: .notAsked)
        }
        /// Nothing on, Codex writes.
        func atRest() {
            recording.showInDemo(settings: settings, credentials: credentials, providerStatus: codex)
            recording.showInDemo(providerStatus: codex)
            after.showInDemo(settings: .init(), liveCheck: .init(), remindersAccess: .notAsked)
            covers.showInDemo(engine: nil)
        }

        // MARK: Every state

        atRest()
        for (day, name) in [
            (3, "summary out of date"), (4, "not sent yet"), (5, "cover, all there"), (6, "no cover, all there"), (7, "no tasks"),
            (8, "not transcribed"), (9, "transcription failed"), (10, "summary failed"), (11, "Cloud run failed, both there"),
            (12, "no microphone"), (13, "no summary"), (14, "long title, many tasks"),
            (101, "ticks unreadable"), (102, "summary unreadable, text saved"), (103, "summary unreadable"),
            (104, "transcript unreadable, text saved"), (105, "no words"), (106, "no people, no tasks, no language"),
            (107, "not transcribed, no sound"), (108, "all there, no sound"), (109, "sound not finished"), (110, "two versions"),
            (111, "not transcribed, a version put away"), (112, "cover skipped"),
        ] { await draw(day, name) }
        for width in [CGFloat(440), 1_100] {
            for (day, name) in [(5, "cover, all there"), (6, "no cover, all there"), (8, "not transcribed")] { await draw(day, name, width: width) }
        }

        for (work, name) in [(MeetingWork.waiting, "waiting"), (.saving, "saving"), (.transcribing, "transcribing")] {
            recording.showInDemo(work: [path(8): work], providerStatus: codex)
            await draw(8, name)
        }
        recording.showInDemo(work: [path(8): .transcribing], uploaded: 0.42, providerStatus: codex)
        await draw(8, "uploading")
        recording.showInDemo(work: [path(6): .transcribing], uploaded: 0.42, providerStatus: codex)
        await draw(6, "uploading again")
        recording.showInDemo(work: [path(6): .summarizing], providerStatus: codex)
        await draw(6, "writing the summary again")
        recording.showInDemo(work: [path(13): .summarizing], providerStatus: codex)
        await draw(13, "writing the summary")
        recording.showInDemo(messages: [path(8): "This meeting's audio was written less than a minute ago, or it is still being recorded. Try again in a minute."], providerStatus: codex)
        await draw(8, "a passing message")

        // MARK: Who gets what

        recording.showInDemo(providerStatus: noAI)
        for (day, name) in [(13, "no summary, no AI"), (10, "summary failed, no AI"), (8, "not transcribed, no AI")] { await draw(day, name) }
        recording.showInDemo(providerStatus: signedOut)
        for (day, name) in [(13, "no summary, signed out"), (10, "summary failed, signed out"), (3, "summary out of date, signed out")] {
            await draw(day, name)
        }
        show(.on(folder: folder))
        for (day, name) in [(8, "not transcribed, all on"), (13, "no summary, all on"), (9, "transcription failed, all on"), (11, "Cloud run failed, all on")] {
            await draw(day, name)
        }
        show(.localServer("this Mac", "http://localhost:11434/v1", folder: folder))
        await draw(13, "no summary, a server on this Mac")
        show(.localServer("elsewhere", "http://gpu-box.example.test:11434/v1", folder: folder))
        await draw(13, "no summary, a server elsewhere")
        atRest()

        // MARK: Tasks, cover, automations

        await draw(6, "a tick just made") {
            let page = MeetingPageModel.demoShown
            if let item = page?.content.summary.value?.actionItems[1] { page?.ticks.set(true, for: item) }
        }
        let results: [MeetingTasksNote.Kind] = [
            .added(.added(2, alreadyThere: 0, list: "Kleoth"), isReminders: true), .added(.added(1, alreadyThere: 2, list: "Kleoth"), isReminders: true),
            .added(.added(0, alreadyThere: 1, list: "Kleoth"), isReminders: true), .added(.busy, isReminders: true),
            .added(.busy, isReminders: false), .added(.noAccess, isReminders: true),
            .added(.failed("Reminders did not answer within 120 s."), isReminders: true), .ticksUnreadable, .tickNotSaved("The disk is full."),
        ]
        await small(VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            ForEach(Array(results.enumerated()), id: \.offset) { MeetingTasksNote($0.element) }
        }.padding().frame(maxWidth: .infinity, alignment: .leading), 440, 260, "lines under the tasks")

        covers.showInDemo(engine: .codex, drawing: [directory(6), directory(5)])
        await draw(6, "drawing a cover")
        await draw(5, "drawing a new cover")
        covers.showInDemo(engine: .codex, failures: [
            directory(6): "Out of OpenRouter credits",
            directory(5): "Codex did not answer within 240 s. It may be busy; its plan can also be used up for today.",
        ])
        await draw(6, "no cover")
        await draw(5, "no new cover")
        covers.showInDemo(engine: .codex)
        let record = CoverRecord(state: .drawn, style: CoverStyle.filmPoster.rawValue, createdAt: "2026-01-05T12:00:00Z", subject: "the lighthouse relaunch")
        covers.demoRating = (.ask(record), nil)
        await draw(5, "the rating after the tasks")
        covers.demoRating = nil

        var failed = AfterMeetingEntry(state: .failed, trigger: .automatic, attempts: 1, queuedAt: .now)
        failed.lastError = "HTTP 500 from the receiver."
        var done = AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: .now)
        done.finishedAt = .now
        for (webhook, name) in [(failed, "an automation failed"), (done, "automations done")] {
            var log = AfterMeetingRecord()
            log[.webhook] = webhook
            log[.notes] = done
            after.showInDemo(settings: .init(), liveCheck: .init(), remindersAccess: .notAsked, records: [directory(6): log])
            await draw(6, name)
        }
        atRest()

        for (day, name) in [(5, "cover"), (110, "two versions"), (112, "cover skipped"), (8, "size only")] {
            await small(MeetingInfo(meeting: meetings[day]!, content: MeetingPageContent(from: directory(day))), 380, 200, "info, \(name)")
        }

        // MARK: The window: glass, the title, three hours

        for width in [CGFloat(440), 660, 1_100] {
            let page = DemoPage(view(6), size: CGSize(width: width, height: 620), appearance: appearance)
            await hold(0.8)
            await wholeTranscript("the player")
            MeetingPageModel.demoShown?.play(from: 42)
            await hold(0.8)
            if MeetingPageModel.demoShown?.player.playing.index != 3 { failures.append("\(look): the fourth turn is not the one that plays") }
            add(page, "\(look) · window, playing, \(Int(width))")
            MeetingPageModel.demoShown?.player.toggle()
            if width == 660 {
                await hold(0.3)
                add(page, "\(look) · window, paused")
                await page.scrollToEnd()
                add(page, "\(look) · window, the end")
                page.scroll(to: 0)
                // The first line of the summary: the title stands in the toolbar too.
                if await !page.shows("Northwind Lighthouses relights") { failures.append("\(look): the page is not back at its top (\(page.offset ?? -1))") }
                if await !page.click(on: "Harbour office call") || (page.window.firstResponder as? NSTextView)?.isEditable != true {
                    failures.append("\(look): a click on the title makes no field")
                }
                add(page, "\(look) · window, the title edited")
                await page.press(.escape)
            }
            page.close()
        }
        let page = DemoPage(view(114), size: CGSize(width: 660, height: 620), appearance: appearance)
        await hold(0.8)
        await wholeTranscript("three hours")
        add(page, "\(look) · window, three hours, the start")
        await page.scrollToEnd()
        add(page, "\(look) · window, three hours, the end")
        if !page.lines().contains(where: { $0.text.contains("Point 2400") }) {
            failures.append("\(look): the last turn of three hours is not at the end of the page")
        }
        page.close()
    }
}
