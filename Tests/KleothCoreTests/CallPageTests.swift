import Foundation
import Testing
@testable import KleothCore

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()
private let british = Locale(identifier: "en_GB")
/// 24 December 2026, 15:04.
private let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 15, minute: 4))!

private func event(_ title: String, at minutes: Double, length: Double = 60, people: [String] = [], link: String = "", isMine: Bool = true) -> CalendarEvents.Event {
    let from = start.addingTimeInterval(minutes * 60), to = from.addingTimeInterval(length * 60)
    var candidate = CalendarCandidate(title: title, start: from, end: to, isAllDay: false, isCancelled: false, declinedByUser: false,
                                      otherAttendeeCount: people.count, linkText: link, eventId: title)
    candidate.belongsToUser = isMine
    let facts = CalendarEventFacts(title: title, participants: people, start: from, end: to, otherAttendees: people.count, eventId: title,
                                   attendees: people.map { MeetingAttendee(name: $0, email: nil) }, notes: "Agenda")
    return .init(candidate: candidate, facts: facts)
}

@Suite struct CalendarEventsTests {
    /// 15:04 now, the next event at 15:30, and a block of one's own that runs.
    private let events = CalendarEvents([event("Focus", at: -30, length: 120), event("Sprint review", at: 26, people: ["Odile", "Bram"])])
    private var pin: CalendarEventKey { CalendarEventKey(id: "Sprint review", start: start.addingTimeInterval(26 * 60)) }

    @Test func thePageShowsTheEventOfTheClick() {
        for minutes in [0.03, 0.33, 10] {
            let shown = events.onPage(at: start, service: nil, pinned: pin, now: start.addingTimeInterval(minutes * 60))
            #expect(shown?.title == "Sprint review")
            #expect(shown?.participants == ["Odile", "Bram"])
        }
    }

    @Test func stopDecidesWithTheMatcher() {
        func title(after minutes: Double) -> String? {
            events.best(at: start, service: nil, pinned: pin, recordingEnd: start.addingTimeInterval(minutes * 60))?.title
        }
        #expect(title(after: 10) == "Focus")
        #expect(title(after: 40) == "Sprint review")
    }

    @Test func withoutAClickThePageShowsTheMeetingsEvent() {
        #expect(events.onPage(at: start, service: nil, pinned: nil, now: start)?.title == "Focus")
        let gone = CalendarEventKey(id: "Deleted", start: start)
        #expect(events.onPage(at: start, service: nil, pinned: gone, now: start)?.title == "Focus")
    }

    @Test func theAppFoundLaterChoosesAgain() {
        let two = CalendarEvents([event("Planning", at: 0, people: ["Wren"]), event("Call", at: 0, people: ["Ines"], link: "https://zoom.us/j/1")])
        #expect(two.best(at: start, service: nil, pinned: nil, recordingEnd: nil)?.title == "Planning")
        #expect(two.best(at: start, service: "Zoom", pinned: nil, recordingEnd: nil)?.title == "Call")
    }

    @Test func anEventOfSomeoneElseKeepsNoPeople() {
        let shared = CalendarEvents([event("Their sync", at: 0, people: ["Wren"], isMine: false)])
        for facts in [shared.best(at: start, service: nil, pinned: nil, recordingEnd: nil), shared.onPage(at: start, service: nil, pinned: nil, now: start)] {
            #expect(facts?.title == "Their sync" && facts?.participants == [] && facts?.notes == nil)
        }
    }

    @Test func theReadReachesTheClickedEvent() {
        #expect(CalendarEvents.fetchEnd(at: start, pinned: nil) == start.addingTimeInterval(300))
        #expect(CalendarEvents.fetchEnd(at: start, pinned: pin) > pin.start)
        #expect(CalendarEvents.fetchEnd(at: start, pinned: CalendarEventKey(id: "a", start: start.addingTimeInterval(-60))) == start.addingTimeInterval(300))
    }
}

@Suite @MainActor struct MeetingCalendarTests {
    /// A calendar that answers when it is told to.
    private actor Store {
        private(set) var reads = 0
        private var waiting: [CheckedContinuation<CalendarEvents?, Never>] = []
        func read() async -> CalendarEvents? {
            reads += 1
            return await withCheckedContinuation { waiting.append($0) }
        }
        func answer(_ events: CalendarEvents?) { waiting.removeFirst().resume(returning: events) }
        func waitForReads(_ count: Int) async { while reads < count { await Task.yield() } }
    }

    private let one = CalendarEvents([event("One", at: 0)]), two = CalendarEvents([event("Two", at: 0)])
    private nonisolated static func first(_ events: CalendarEvents) -> CalendarEventFacts? { events.best(at: start, service: nil, pinned: nil, recordingEnd: nil) }

    @Test func twoAskersOneRead() async {
        let calendar = MeetingCalendar(), store = Store()
        async let first = calendar.events(for: "a") { await store.read() }
        async let second = calendar.events(for: "a") { await store.read() }
        await store.waitForReads(1)
        #expect(calendar.finished("a") == nil)
        await store.answer(one)
        let both = await [first, second], third = await calendar.events(for: "a") { await store.read() }
        #expect(both == [one, one] && third == one)
        #expect(calendar.finished("a") == one)
        #expect(calendar.finished("b") == nil)
        #expect(await store.reads == 1)
    }

    @Test func anAnswerAfterTheEndIsNotKept() async {
        let calendar = MeetingCalendar(), store = Store()
        async let late = calendar.events(for: "a") { await store.read() }
        await store.waitForReads(1)
        calendar.ended("a")
        async let next = calendar.events(for: "b") { await store.read() }
        await store.waitForReads(2)
        await store.answer(one)
        let answer = await late
        #expect(answer == one)
        #expect(calendar.finished("a") == nil && calendar.finished("b") == nil)
        await store.answer(two)
        let other = await next
        #expect(other == two)
        #expect(calendar.finished("b") == two)
    }

    @Test func withoutAccessTheNextOneAsksAgain() async {
        let calendar = MeetingCalendar()
        let first = await calendar.events(for: "a") { nil }, second = await calendar.events(for: "a") { [one] in one }
        #expect(first == nil && second == one)
    }

    @Test func stopTakesTheFinishedAnswerWithoutARead() async {
        let store = Store()
        let finished = await MeetingCalendar.atStop(one, read: { await store.read() }, pick: Self.first)
        let read = await MeetingCalendar.atStop(nil, read: { [two] in two }, pick: Self.first)
        #expect(finished?.title == "One" && read?.title == "Two")
        #expect(await store.reads == 0)
    }

    /// The event was made during the call.
    @Test func anAnswerWithoutTheEventIsReadOnceMore() async {
        let found = await MeetingCalendar.atStop(CalendarEvents([]), read: { [two] in two }, pick: Self.first)
        let none = await MeetingCalendar.atStop(CalendarEvents([]), read: { nil }, pick: Self.first)
        #expect(found?.title == "Two" && none == nil)
    }

    @Test(.timeLimit(.minutes(1))) func stopLeavesAReadThatHangs() async {
        let began = Date()
        for finished in [nil, CalendarEvents([])] {
            let answer = await MeetingCalendar.atStop(finished, seconds: 0.2, read: {
                // Not cancellable, like a call into EventKit.
                await withCheckedContinuation { (hung: CheckedContinuation<CalendarEvents?, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { hung.resume(returning: nil) }
                }
            }, pick: Self.first)
            #expect(answer == nil)
        }
        #expect(Date().timeIntervalSince(began) < 3)
        #expect(MeetingCalendar.longest == 3)
    }
}

@Suite struct LiveCallTests {
    @Test func theIdOutlivesTheFolder() throws {
        let name = "kleoth-invented-\(UUID().uuidString)"
        let folder = URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = LiveCall.id(folder)
        #expect(id == "/tmp/\(name)" && id == LiveCall.id(URL(fileURLWithPath: "/tmp/\(name)")))
        try FileManager.default.removeItem(at: folder)
        #expect(LiveCall.id(folder) == id)
    }

    @Test func titleAndLine() {
        var call = LiveCall(folder: URL(fileURLWithPath: "/tmp/kleoth-invented/meeting-1"), since: start)
        #expect(call.title(calendar: calendar, locale: british) == "Meeting at 15:04")
        #expect(call.line(calendar: calendar, locale: british) == "Since 15:04")
        call.app = "Zoom"
        call.event = event("Sprint review", at: 0, people: ["Odile", "bram@example.com"]).facts
        #expect(call.title(calendar: calendar, locale: british) == "Sprint review")
        #expect(call.line(calendar: calendar, locale: british) == "Since 15:04 · Zoom · Odile, bram")
    }

    @Test func texts() {
        #expect(MeetingText.answers(1) == "1 answer" && MeetingText.answers(3) == "3 answers")
        #expect(MeetingText.level("You", device: "Desk Microphone", hasSound: true) == "You, Desk Microphone, sound")
        #expect(MeetingText.level("Them", device: nil, hasSound: false) == "Them, no sound")
        #expect(MeetingText.lastTime(start.addingTimeInterval(-2 * 86_400), now: start, calendar: calendar, locale: british) == "Last time: Tuesday 22 December")
        #expect(MeetingText.lastTime(start.addingTimeInterval(-86_400), now: start, calendar: calendar, locale: british) == "Last time: yesterday")
    }
}

@Suite struct CallLevelsTests {
    /// Changes with every reading.
    private func sound(_ index: Int) -> Double { 0.02 + Double(index % 2) * 0.01 }

    @Test func aMinuteOfQuiet() {
        var levels = CallLevels()
        for _ in 0..<599 { levels.add(0) }
        #expect(!levels.isSilent)
        levels.add(0)
        #expect(levels.isSilent && !levels.hasSound)
        levels.add(sound(0))
        #expect(!levels.isSilent && levels.hasSound)
    }

    @Test func oneSoundStartsItAgain() {
        var levels = CallLevels()
        for _ in 0..<590 { levels.add(0) }
        levels.add(sound(0))
        for _ in 0..<599 { levels.add(0) }
        #expect(!levels.isSilent)
    }

    @Test func notSeenStartsItAgain() {
        var levels = CallLevels()
        for _ in 0..<599 { levels.add(0) }
        levels.pause()
        #expect(!levels.hasSound)
        for _ in 0..<599 { levels.add(0) }
        #expect(!levels.isSilent)
        levels.add(0)
        #expect(levels.isSilent)
    }

    @Test func aLevelThatStandsStillIsNoSound() {
        var levels = CallLevels()
        for _ in 0..<9 { levels.add(0.05) }
        #expect(levels.hasSound && levels.bars.last! > 0)
        levels.add(0.05)
        #expect(levels.bars.last == 0)
        for _ in 0..<599 { levels.add(0.05) }
        #expect(levels.isSilent && !levels.hasSound)
    }

    @Test func whereQuietEnds() {
        func hasSound(_ level: Double) -> Bool { var levels = CallLevels(); levels.add(level); return levels.hasSound }
        #expect(hasSound(0.000_11))
        #expect(!hasSound(0.000_09))
        #expect(!hasSound(.nan) && !hasSound(0) && !hasSound(-1))
        #expect(!CallLevels().hasSound)
    }

    @Test func ninetyBarsNewestLast() {
        var levels = CallLevels()
        for index in 0..<200 { levels.add(index < 199 ? 0 : 0.5) }
        #expect(levels.bars.count == 90)
        #expect(levels.bars.last! > 0.5 && levels.bars.dropLast().allSatisfy { $0 == 0 })
        #expect(levels.bars.allSatisfy { (0...1).contains($0) })
    }
}

/// `#expect` takes no mutating call.
private final class Window {
    private var place = CallPlace()
    var folder: String? { place.folder }
    var isLooking: Bool { place.isLooking }
    var isElsewhere: Bool { place.isElsewhere }
    func on(_ event: CallPlace.Event, listed: [CallPlace.Listed] = []) -> CallPlace.Step { place.on(event, listed: listed) }
}

@Suite struct CallPlaceTests {
    private let folder = "/Users/odile/Calls/meeting-2026-12-24-150400"
    private let other = CallPlace.Listed(id: "x", path: "/Users/odile/Calls/meeting-2026-12-23-100000")
    private var listed: CallPlace.Listed { .init(id: "call", path: folder) }

    private func open(isSaving: Bool = false) -> Window {
        let place = Window()
        #expect(place.on(.opened(folder, isSaving: isSaving)) == .stay)
        #expect(place.folder == folder)
        return place
    }

    @Test func stopLeadsToTheMeeting() {
        let place = open()
        #expect(place.on(.saving(folder)) == .stay && place.folder == folder)
        #expect(place.on(.ended(folder, folderIsThere: true), listed: [other, listed]) == .open("call"))
        #expect(place.folder == nil)
    }

    @Test func aStopWhileSomethingElseIsReadChangesNothing() {
        var place = Window()
        #expect(place.on(.saving(folder)) == .stay)
        #expect(place.on(.ended(folder, folderIsThere: true), listed: [listed]) == .stay)
        #expect(place.on(.ended(nil, folderIsThere: false)) == .stay)
        #expect(place.on(.listChanged, listed: [listed]) == .stay)
        place = open()
        #expect(place.on(.ended(other.path, folderIsThere: true), listed: [other]) == .stay && place.folder == folder)
    }

    @Test func aMeetingMovedHomeIsFoundByItsName() {
        let place = open()
        let moved = CallPlace.Listed(id: "home", path: "/Volumes/Work/Kleoth/meeting-2026-12-24-150400")
        #expect(place.on(.ended(folder, folderIsThere: true), listed: [other, moved]) == .open("home"))
    }

    @Test func thePathComesBeforeTheName() {
        let place = open()
        let same = CallPlace.Listed(id: "same name", path: "/elsewhere/meeting-2026-12-24-150400")
        #expect(place.on(.ended(folder, folderIsThere: true), listed: [same, listed]) == .open("call"))
    }

    @Test func aMeetingListedLateIsWaitedFor() {
        let place = open()
        #expect(place.on(.ended(folder, folderIsThere: true), listed: [other]) == .stay)
        #expect(place.isLooking && !place.isElsewhere && place.folder == folder)
        #expect(place.on(.listChanged, listed: [other]) == .stay && place.isLooking)
        #expect(place.on(.listChanged, listed: [other, listed]) == .open("call"))
    }

    @Test func aMeetingInAnotherFolderSaysWhere() {
        let place = open()
        _ = place.on(.ended(folder, folderIsThere: true), listed: [other])
        #expect(place.on(.waited, listed: [other]) == .stay)
        #expect(place.isElsewhere && place.folder == folder)
        #expect(place.on(.waited) == .stay && place.isElsewhere)
        // Brought home later.
        #expect(place.on(.listChanged, listed: [listed]) == .open("call"))
    }

    @Test func nothingRecordedGoesBack() {
        var place = open()
        #expect(place.on(.ended(folder, folderIsThere: false), listed: [other]) == .back && place.folder == nil)
        place = open()
        #expect(place.on(.ended(nil, folderIsThere: false)) == .back && place.folder == nil)
        // That stop is not the one being saved.
        place = open(isSaving: true)
        #expect(place.on(.ended(nil, folderIsThere: false)) == .stay && place.folder == folder)
    }

    @Test func whatLeavesAndWhatStays() {
        for event in [CallPlace.Event.sectionChanged, .filterChanged, .renamed, .listChanged, .waited, .saving(other.path)] {
            let place = open()
            #expect(place.on(event, listed: [listed]) == .stay && place.folder == folder)
        }
        for event in [CallPlace.Event.picked, .windowClosed] {
            let place = open()
            #expect(place.on(event, listed: [listed]) == .stay && place.folder == nil)
        }
    }
}

@Suite struct LastTimeTests {
    private func call(_ library: LibraryFixture, people: [String], series: String? = nil) -> LiveCall {
        var call = LiveCall(folder: library.root.appendingPathComponent("meeting-2026-12-24-150400"), since: start)
        call.event = CalendarEventFacts(title: "Sprint review", participants: people, start: start, end: start.addingTimeInterval(3_600),
                                        otherAttendees: people.count, eventId: "e", seriesKey: series,
                                        attendees: people.map { MeetingAttendee(name: $0, email: nil) })
        return call
    }

    private func add(_ library: LibraryFixture, _ name: String, day: String, people: [String], tldr: String, series: String? = nil) throws -> URL {
        try library.meeting(name, startedAt: "\(day)T10:00:00Z", participants: people, duration: nil, summary: [
            "tldr": tldr, "action_items": [["owner": "Odile", "task": "Send the plan"], ["owner": "Bram", "task": "Book the room"]],
            "per_speaker_highlights": [],
        ], context: series.map { ["calendar_series_key": $0] })
    }

    @Test func theSamePeople() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let older = try add(library, "meeting-2026-12-22-100000", day: "2026-12-22", people: ["Odile", "Bram"], tldr: "The plan is ready.")
        // Tamsin is in the call, and wasn't there.
        _ = try add(library, "meeting-2026-12-23-100000", day: "2026-12-23", people: ["Odile"], tldr: "Only Odile.")
        try MeetingTaskStore().set(true, for: ActionItem(owner: "Bram", task: "Book the room"), at: start, in: older)

        let found = LastTime.find(for: call(library, people: ["Odile", "Bram"]), in: library.root)
        #expect(found?.summary == "The plan is ready." && found?.openTasks == ["Send the plan"])
        #expect(LastTime.find(for: call(library, people: ["Odile", "Tamsin"]), in: library.root) == nil)
    }

    @Test func theSeriesFirst() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        _ = try add(library, "meeting-2026-12-17-100000", day: "2026-12-17", people: ["Odile", "Bram"], tldr: "Last week's review.", series: "s")
        _ = try add(library, "meeting-2026-12-22-100000", day: "2026-12-22", people: ["Odile", "Bram"], tldr: "Something else.")
        #expect(LastTime.find(for: call(library, people: ["Odile", "Bram"], series: "s"), in: library.root)?.summary == "Last week's review.")
    }

    @Test func nothingToShow() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        // Itself, a later one, and one without a summary.
        _ = try add(library, "meeting-2026-12-24-150400", day: "2026-12-24", people: ["Odile"], tldr: "Itself.")
        _ = try add(library, "meeting-2026-12-26-100000", day: "2026-12-26", people: ["Odile"], tldr: "Later.")
        try library.meeting("meeting-2026-12-20-100000", startedAt: "2026-12-20T10:00:00Z", participants: ["Odile"])
        #expect(LastTime.find(for: call(library, people: ["Odile"]), in: library.root) == nil)
        var without = call(library, people: ["Odile"])
        without.event = nil
        #expect(LastTime.find(for: without, in: library.root) == nil)
    }

    @Test func ticksThatCantBeReadShowEveryTask() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let older = try add(library, "meeting-2026-12-22-100000", day: "2026-12-22", people: ["Odile"], tldr: "The plan is ready.")
        try Data("no".utf8).write(to: older.appendingPathComponent("tasks.json"))
        #expect(LastTime.find(for: call(library, people: ["Odile"]), in: library.root)?.openTasks == ["Send the plan", "Book the room"])
    }
}
