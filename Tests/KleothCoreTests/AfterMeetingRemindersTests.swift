import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingRemindersTests {
    typealias R = AfterMeetingReminders

    let items = [
        ActionItem(owner: "Sam Invented", task: "Send the invented agenda", due: "2026-01-09"),
        ActionItem(owner: "You", task: "Water the sample plant"),
        ActionItem(owner: "Alex Example", task: "Book the sample room"),
        ActionItem(owner: "unassigned", task: "Decide on the made-up date", due: "next week"),
        ActionItem(owner: "", task: "Order invented snacks"),
        ActionItem(owner: "Me", task: "  "),                          // blank task: never a reminder
        ActionItem(owner: "sam  invented", task: "send the INVENTED   agenda"),   // the same task again
    ]

    var names: Set<String> { R.userNames(speakerNames: ["speaker_0": "Sam Invented", "speaker_1": "Alex Example"], userName: "") }

    @Test func mineAndUnassignedByDefaultEveryoneOnRequest() {
        let summary = AfterMeetingFixture.summary(items: items)
        let mine = R.items(in: summary, userNames: names, everyone: false).map(\.task)
        #expect(mine == ["Send the invented agenda", "Water the sample plant", "Decide on the made-up date", "Order invented snacks"])
        let all = R.items(in: summary, userNames: names, everyone: true).map(\.task)
        #expect(all == ["Send the invented agenda", "Water the sample plant", "Book the sample room",
                        "Decide on the made-up date", "Order invented snacks"])
    }

    @Test func theUserIsTheMicLaneTheSettingsNameOrYou() {
        let fromSettings = R.userNames(speakerNames: [:], userName: "  Robin   Invented ")
        #expect(fromSettings == ["you", "me", "robin invented"])
        #expect(R.isUnassigned("unassigned") && R.isUnassigned("  ") && R.isUnassigned("null") && R.isUnassigned("<owner>"))
        #expect(!R.isUnassigned("Alex Example"))
    }

    @Test func itemKeysIgnoreCaseSpacingAndOwner() {
        let a = R.itemKey(ActionItem(owner: "You", task: "Send the  Agenda"))
        let b = R.itemKey(ActionItem(owner: "Alex", task: "send the agenda\n"))
        let c = R.itemKey(ActionItem(owner: "You", task: "Send the agenda today"))
        #expect(a == b && a != c)
        #expect(a.count == 16 && a.allSatisfy(\.isHexDigit))
    }

    @Test func aDraftCarriesTheMeetingAndAPlainDueDay() {
        let meeting = AfterMeetingFixture.meeting()
        let draft = R.draft(for: ActionItem(owner: "Alex Example", task: "Book the sample room", due: "2026-01-09"),
                            meeting: meeting, userNames: names)
        #expect(draft.title == "Book the sample room")
        #expect(draft.notes == "Invented planning · 2026-01-01\nOwner: Alex Example\nDue: 2026-01-09\nkleoth://meeting/meeting-2026-01-01-100000")
        #expect(draft.url == "kleoth://meeting/meeting-2026-01-01-100000")
        #expect(draft.dueDay == DateComponents(year: 2026, month: 1, day: 9))
        // The user's own item does not name its owner.
        let own = R.draft(for: ActionItem(owner: "You", task: "Send it"), meeting: meeting, userNames: names)
        #expect(!own.notes.contains("Owner:"))
        #expect(R.dueDay("Friday") == nil && R.dueDay("2026-13-01") == nil && R.dueDay("2026-1-9") == nil)
    }

    @Test func syncMakesEachReminderOnceAcrossRuns() async {
        let backend = FakeRemindersBackend()
        let meeting = AfterMeetingFixture.meeting(summary: AfterMeetingFixture.summary(items: items))
        let made = LinkBox()
        let first = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: [],
                                 backend: backend, made: { made.add($0) })
        #expect(first == .done("4 reminders added to “Kleoth”"))
        #expect(backend.lists == ["list-1": "Kleoth"])
        #expect(made.links.count == 4)
        #expect(Set(backend.created.map(\.list)) == ["list-1"])

        // Run again: nothing new. Then the summary gains an item: only that one.
        let again = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: made.links,
                                 backend: backend, made: { made.add($0) })
        #expect(again == .done("Nothing new: 4 already in Reminders"))
        #expect(backend.created.count == 4)

        var more = items
        more.append(ActionItem(owner: "You", task: "Write the invented follow-up"))
        let changed = AfterMeetingFixture.meeting(summary: AfterMeetingFixture.summary(items: more))
        let third = await R.sync(meeting: changed, settings: AfterMeetingSettings(), userName: "", existing: made.links,
                                 backend: backend, made: { made.add($0) })
        #expect(third == .done("1 reminder added to “Kleoth”"))
        #expect(backend.created.last?.draft.title == "Write the invented follow-up")
        #expect(backend.lists.count == 1)    // the Kleoth list is found, not made twice
    }

    @Test func aFailurePartWayKeepsWhatWasMade() async {
        let backend = FakeRemindersBackend()
        backend.failCreateAfter = 2
        let meeting = AfterMeetingFixture.meeting(summary: AfterMeetingFixture.summary(items: items))
        let made = LinkBox()
        let outcome = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: [],
                                   backend: backend, made: { made.add($0) })
        #expect(outcome == .transient("Reminders refused a reminder: invented failure (2 added before it)"))
        #expect(made.links.count == 2)
        backend.failCreateAfter = nil
        let retry = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: made.links,
                                 backend: backend, made: { made.add($0) })
        #expect(retry == .done("2 reminders added to “Kleoth”"))
        #expect(backend.created.count == 4)
    }

    @Test func noAccessOrAMissingListFails() async {
        let meeting = AfterMeetingFixture.meeting()
        let denied = FakeRemindersBackend()
        denied.access = false
        let noAccess = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: [],
                                    backend: denied, made: { _ in })
        guard case .permanent = noAccess else { Issue.record("\(noAccess)"); return }

        var settings = AfterMeetingSettings()
        settings.remindersList = "gone-list"
        let missing = await R.sync(meeting: meeting, settings: settings, userName: "", existing: [],
                                   backend: FakeRemindersBackend(), made: { _ in })
        #expect(missing == .permanent("The Reminders list picked in Settings is gone: pick another."))
    }

    @Test func noItemsMakesNoList() async {
        let backend = FakeRemindersBackend()
        let meeting = AfterMeetingFixture.meeting(summary: AfterMeetingFixture.summary(items: [ActionItem(owner: "Alex Example", task: "Theirs")]))
        let outcome = await R.sync(meeting: meeting, settings: AfterMeetingSettings(), userName: "", existing: [],
                                   backend: backend, made: { _ in })
        #expect(outcome == .done("No tasks for you"))
        var everyone = AfterMeetingSettings()
        everyone.remindersEveryone = true
        let none = await R.sync(meeting: AfterMeetingFixture.meeting(summary: AfterMeetingFixture.summary(items: [])),
                                settings: everyone, userName: "", existing: [], backend: backend, made: { _ in })
        #expect(none == .done("No tasks"))
        #expect(backend.resolveCalls == 0 && backend.lists.isEmpty)
    }
}

final class LinkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ReminderLink] = []
    var links: [ReminderLink] { lock.withLock { stored } }
    func add(_ link: ReminderLink) { lock.withLock { stored.append(link) } }
}
