import Foundation
import Testing
@testable import KleothCore

/// Add to Reminders on the meeting page (redesign §4.2), beside the automation.
@Suite final class AddToRemindersTests {
    private typealias R = AfterMeetingReminders
    private let library: LibraryFixture
    private let lamp = "Order the lamp glass", call = "Call the harbour office"

    init() throws { library = try LibraryFixture() }

    deinit { library.remove() }

    /// A meeting on disk as the engine reads it, and an empty Reminders.
    private func fixture(tasks: [String], owner: String = "Wren") throws -> (AfterMeetingMeeting, FakeRemindersBackend) {
        let dir = try library.meeting(
            "meeting-2026-01-05-100000-\(UUID().uuidString.prefix(8))", title: "Harbour call", startedAt: "2026-01-05T10:00:00Z",
            duration: nil, summary: LibraryFixture.summary(tldr: "The lamp is late.", actionItems: tasks.map { (owner, $0, nil) }))
        return (try AfterMeetingMeeting.load(from: dir), FakeRemindersBackend())
    }

    private func add(_ items: [ActionItem]? = nil, of meeting: AfterMeetingMeeting, _ backend: FakeRemindersBackend,
                     settings: AfterMeetingSettings = .init(), deadline: TimeInterval = 120) async -> ReminderAddResult {
        await R.add(items ?? meeting.summary.actionItems, of: meeting, settings: settings, userName: "Wren",
                    backend: backend, deadline: deadline)
    }

    private func engine(_ backend: FakeRemindersBackend) -> AfterMeetingEngine {
        var settings = AfterMeetingSettings()
        settings.remindersEnabled = true
        return AfterMeetingEngine(settings: settings, userName: "Wren", runner: MockProcessRunner(stdout: ""),
                                  transport: MockTransport(outcomes: []), reminders: backend, inheritedEnvironment: [:])
    }

    private func runAutomaticRound(_ meeting: AfterMeetingMeeting, _ backend: FakeRemindersBackend) async throws {
        let engine = engine(backend)
        #expect(try engine.begin(.reminders, in: meeting.directory, trigger: .automatic) != nil)
        #expect(await engine.attempt(.reminders, in: meeting.directory)?.state == .done)
    }

    private func actionsFile(_ meeting: AfterMeetingMeeting) -> URL { AfterMeetingStore().url(in: meeting.directory) }

    private func write(_ json: String, of meeting: AfterMeetingMeeting) throws {
        try Data(json.utf8).write(to: actionsFile(meeting))
    }

    private func object(of meeting: AfterMeetingMeeting) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: actionsFile(meeting))) as? [String: Any])
    }

    private func reminders(in object: [String: Any]) -> [[String: String]]? {
        ((object["actions"] as? [String: Any])?["reminders"] as? [String: Any])?["reminders"] as? [[String: String]]
    }

    // MARK: Nothing is written where the automation never ran

    @Test func withoutAnEntryNothingIsWritten() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(!FileManager.default.fileExists(atPath: actionsFile(meeting).path))
    }

    @Test func theAutomaticRoundStillRunsAndMakesNothingTwice() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp, call])
        _ = await add([meeting.summary.actionItems[0]], of: meeting, backend)
        backend.move("reminder-1", toList: "Shopping")
        backend.rename("reminder-1", "order the  Lamp glass")
        let record = AfterMeetingStore().load(in: meeting.directory)
        #expect(AfterMeetingPlan.automatic(enabled: [.reminders], record: record) == [.reminders])
        try await runAutomaticRound(meeting, backend)
        #expect(backend.created.map(\.draft.title) == [lamp, call])
        #expect(AfterMeetingStore().load(in: meeting.directory)[.reminders]?.reminders?.map(\.reminderId) == ["reminder-1", "reminder-2"])
    }

    /// The automation is off, and no other action runs or is recorded.
    @Test func anActionOfAnotherKindGetsNoEntryBesideIt() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        try write(#"{"version":1,"actions":{"notes":{"state":"done","trigger":"automatic","attempts":1,"queued_at":"2026-01-05T11:00:00Z"}}}"#, of: meeting)
        let before = try Data(contentsOf: actionsFile(meeting))
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(try Data(contentsOf: actionsFile(meeting)) == before)
    }

    // MARK: An entry gets the id and nothing else

    @Test(arguments: [
        #""state":"failed","trigger":"automatic","attempts":6,"queued_at":"2026-01-05T11:00:00Z","last_error":"x","later":{"a":1}"#,
        #""state":"paused","later":{"a":1}"#,
    ])
    func anEntryGetsOnlyTheId(_ entry: String) async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        try write(#"""
        {"version":7,"else":true,"actions":{"notes":{"state":"later"},"reminders":{\#(entry),
         "reminders":[{"item_key":"0000000000000000","reminder_id":"old","more":"m"}]}}}
        """#, of: meeting)
        let before = try object(of: meeting)
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))

        var after = try object(of: meeting)
        #expect(reminders(in: after) == [
            ["item_key": "0000000000000000", "reminder_id": "old", "more": "m"],
            ["item_key": R.itemKey(meeting.summary.actionItems[0]), "reminder_id": "reminder-1"],
        ])
        // With the list as it was, everything is as it was.
        var actions = try #require(after["actions"] as? [String: Any])
        var changed = try #require(actions["reminders"] as? [String: Any])
        changed["reminders"] = reminders(in: before)
        actions["reminders"] = changed
        after["actions"] = actions
        #expect(NSDictionary(dictionary: after).isEqual(to: before))
    }

    @Test(arguments: [
        "not json", "[1]", #"{"actions":[]}"#, #"{"version":1,"actions":{"reminders":"later"}}"#,
        #"{"version":1,"actions":{"reminders":{"state":"done","reminders":"later"}}}"#,
    ])
    func aBrokenActionsFileIsLeftAlone(_ text: String) async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        try write(text, of: meeting)
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(try Data(contentsOf: actionsFile(meeting)) == Data(text.utf8))
    }

    // MARK: Never twice

    @Test func aSecondClickAddsNothing() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        _ = await add(of: meeting, backend)
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
        backend.move("reminder-1", toList: "Shopping")
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
        backend.rename("reminder-1", " ORDER the lamp\u{A0}glass")
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
        #expect(backend.created.count == 1)
    }

    @Test func aNewTitleInRemindersIsStillTheSame() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        try await runAutomaticRound(meeting, backend)
        backend.rename("reminder-1", "Lamp!")
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
        #expect(backend.created.count == 1)
    }

    @Test func aDeletedOneIsMadeAgain() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        try await runAutomaticRound(meeting, backend)
        backend.delete("reminder-1")
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(try reminders(in: object(of: meeting)) == [
            ["item_key": R.itemKey(meeting.summary.actionItems[0]), "reminder_id": "reminder-2"]])

        // The automation, asked again by hand, leaves a deleted one deleted.
        backend.delete("reminder-2")
        _ = try await engine(backend).runByHand(.reminders, in: meeting.directory, retries: false)
        #expect(backend.created.count == 2)
    }

    @Test func anIdFromAnotherMac() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        _ = await add(of: meeting, backend)
        let key = R.itemKey(meeting.summary.actionItems[0])
        try write(#"{"version":1,"actions":{"reminders":{"state":"done","trigger":"automatic","attempts":1,"queued_at":"2026-01-05T11:00:00Z","reminders":[{"item_key":"\#(key)","reminder_id":"other-mac"}]}}}"#, of: meeting)
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
        #expect(backend.created.count == 1)
        #expect(try reminders(in: object(of: meeting)) == [["item_key": key, "reminder_id": "reminder-1"]])
    }

    /// The same task in another meeting is another reminder.
    @Test func anotherMeetingsReminderIsNotThisOne() async throws {
        let (first, backend) = try fixture(tasks: [lamp])
        _ = await add(of: first, backend)
        let (second, _) = try fixture(tasks: [lamp])
        #expect(await add(of: second, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
    }

    /// Two tasks that read the same once the addresses are out are still two.
    @Test func oneReminderStandsForOneTask() async throws {
        let (meeting, backend) = try fixture(tasks: ["Write to odile@example.com", "Write to odile@example.org"])
        _ = await add([meeting.summary.actionItems[0]], of: meeting, backend)
        try await runAutomaticRound(meeting, backend)
        #expect(backend.created.count == 2)
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 2, list: "Kleoth"))
    }

    /// A failed search doesn't say what is there: nothing is made, no list either.
    @Test func aSearchThatFailedIsNotNoneFound() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        backend.searchError = .searchFailed
        #expect(await add(of: meeting, backend) == .failed("Reminders didn't answer."))
        #expect(backend.created.isEmpty && backend.lists.isEmpty)
        backend.searchError = nil
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))

        // The automation tries again later, and then finds it.
        backend.searchError = .searchFailed
        let engine = engine(backend)
        try engine.begin(.reminders, in: meeting.directory, trigger: .automatic)
        let failed = await engine.attempt(.reminders, in: meeting.directory)
        #expect(failed?.state == .pending && failed?.nextAttemptAt != nil && failed?.lastError == "Reminders didn't answer.")
        #expect(backend.created.count == 1)
        backend.searchError = nil
        #expect(await engine.attempt(.reminders, in: meeting.directory)?.state == .done)
        #expect(backend.created.count == 1)
    }

    // MARK: Which tasks

    @Test func openItems() {
        func item(_ owner: String, _ task: String) -> ActionItem { ActionItem(owner: owner, task: task) }
        let items = [item("Wren", "a"), item("unassigned", "b"), item("Tomas", "c"), item("Wren", "ticked"),
                     item("You", "made"), item("Wren", "made and deleted")]
        let summary = AfterMeetingFixture.summary(items: items)
        let names = R.userNames(speakerNames: [:], userName: "Wren")
        let made = [items[4], items[5]].map { ReminderLink(itemKey: R.itemKey($0), reminderId: "r") }
        func open(everyone: Bool, _ ticks: MeetingTicks) -> [String] {
            R.openItems(in: summary, userNames: names, everyone: everyone, made: made, isDone: ticks.isDone).map(\.task)
        }
        let ticks = MeetingTicks.done([R.itemKey(items[3])])
        #expect(open(everyone: false, ticks) == ["a", "b"])
        #expect(open(everyone: true, ticks) == ["a", "b", "c"])
        #expect(open(everyone: false, .unreadable) == ["a", "b", "ticked"])
    }

    @Test func anyOwnersTask() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp], owner: "Tomas")
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(backend.created.first?.draft.notes.split(separator: "\n").contains("Owner: Tomas") == true)
    }

    @Test func noAddressGoesOut() async throws {
        let (meeting, backend) = try fixture(tasks: ["Write to odile@example.com"], owner: "ines@example.com")
        _ = await add(of: meeting, backend)
        let draft = try #require(backend.created.first?.draft)
        #expect(draft.notes.split(separator: "\n").contains("Owner: ines") && draft.title == "Write to odile")
        #expect(!draft.notes.contains("@"))
        #expect(await add(of: meeting, backend) == .added(0, alreadyThere: 1, list: "Kleoth"))
    }

    @Test func aTaskWithoutTextMakesNothing() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        guard case .failed = await add([ActionItem(owner: "Wren", task: " ")], of: meeting, backend) else {
            Issue.record("a blank task was added"); return
        }
        #expect(backend.created.isEmpty && backend.lists.isEmpty)
    }

    // MARK: When it can't

    /// The first create is still going when the time is up: it lands, and nothing after it is made.
    @Test func afterTheDeadlineNothingMoreIsMade() async throws {
        for automatic in [false, true] {
            let (meeting, backend) = try fixture(tasks: [lamp, call, "Send the draft"])
            let gate = DispatchSemaphore(value: 0)
            backend.firstCreate = {
                await withCheckedContinuation { continuation in
                    Thread.detachNewThread {
                        _ = gate.wait(timeout: .now() + 60)
                        continuation.resume()
                    }
                }
            }
            if automatic {
                var engine = engine(backend)
                engine.remindersDeadline = 0.1
                try engine.begin(.reminders, in: meeting.directory, trigger: .automatic)
                let entry = await engine.attempt(.reminders, in: meeting.directory)
                #expect(entry?.state == .pending && entry?.lastError?.contains("didn't answer") == true)
            } else {
                guard case .failed(let line) = await add(of: meeting, backend, deadline: 0.1) else {
                    Issue.record("not failed"); return
                }
                #expect(line.contains("didn't answer"))
            }
            #expect(backend.created.isEmpty)
            gate.signal()
            for _ in 0..<100 where backend.created.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .seconds(1))
            #expect(backend.created.map(\.draft.title) == [lamp])
        }
    }

    @Test func anotherRunIsBusy() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        let url = meeting.directory.appendingPathComponent(AfterMeetingStore.runLockName)
        let held = try #require(AfterMeetingLock(url, wait: false))
        #expect(await add(of: meeting, backend) == .busy)
        #expect(backend.created.isEmpty)
        held.release()
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
        #expect(AfterMeetingLock(url, wait: false) != nil)      // and it is given back
    }

    /// The lock is held until the end: no automation starts in between.
    @Test func whileItRunsTheMeetingIsBusy() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        let url = meeting.directory.appendingPathComponent(AfterMeetingStore.runLockName)
        let free = LockedFlag()
        backend.firstCreate = { if AfterMeetingLock(url, wait: false) != nil { free.set() } }
        _ = await add(of: meeting, backend)
        #expect(backend.created.count == 1 && !free.isSet)
    }

    @Test func aFolderThatTakesNoLockIsNotBusy() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        chmod(meeting.directory.path, 0o500)
        defer { chmod(meeting.directory.path, 0o755) }
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 0, list: "Kleoth"))
    }

    @Test func noAccess() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        backend.access = false
        #expect(await add(of: meeting, backend) == .noAccess)
        #expect(backend.resolveCalls == 0)
        backend.access = true
        backend.listError = .noAccess       // taken away meanwhile
        #expect(await add(of: meeting, backend) == .noAccess)
    }

    @Test func theListIsGone() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp])
        var settings = AfterMeetingSettings()
        settings.remindersList = "gone-list"
        #expect(await add(of: meeting, backend, settings: settings)
            == .failed("The Reminders list picked in Settings is gone: pick another."))
    }

    @Test func aRefusedReminderSaysWhy() async throws {
        let (meeting, backend) = try fixture(tasks: [lamp, call])
        backend.failCreateAfter = 1
        #expect(await add(of: meeting, backend) == .failed("Reminders refused a reminder: invented failure (1 added before it)"))
        backend.failCreateAfter = nil
        #expect(await add(of: meeting, backend) == .added(1, alreadyThere: 1, list: "Kleoth"))
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
