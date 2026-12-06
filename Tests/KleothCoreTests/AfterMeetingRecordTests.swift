import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingRecordTests {
    let t0 = AfterMeetingFixture.start

    @Test func entriesRoundTripAsSnakeCase() throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AfterMeetingStore()
        let entry = AfterMeetingEntry(
            state: .pending, trigger: .byHand, attempts: 2, queuedAt: t0, lastAttemptAt: t0.addingTimeInterval(5),
            nextAttemptAt: t0.addingTimeInterval(305), lastError: "Exit 75: busy",
            reminders: [ReminderLink(itemKey: "abc", reminderId: "r1")], noteFile: "n.md", noteHash: "ff")
        try store.save(entry, for: .reminders, in: dir)
        #expect(store.load(in: dir)[.reminders] == entry)

        let text = try String(contentsOf: store.url(in: dir), encoding: .utf8)
        for key in ["\"version\" : 1", "\"by_hand\"", "\"next_attempt_at\"", "\"last_error\"", "\"item_key\"",
                    "\"reminder_id\"", "\"note_file\"", "\"note_hash\"", "\"queued_at\""] {
            #expect(text.contains(key), "\(key)")
        }
    }

    @Test func savingOneActionKeepsTheOthersAndUnknownKeys() throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AfterMeetingStore()
        let future = #"{"version": 1, "from_a_newer_kleoth": {"x": 1}, "actions": {"slack": {"state": "done"}}}"#
        try Data(future.utf8).write(to: store.url(in: dir))

        try store.save(AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0), for: .notes, in: dir)
        try store.save(AfterMeetingEntry(trigger: .automatic, queuedAt: t0), for: .command, in: dir)
        var notes = store.load(in: dir)[.notes]
        #expect(notes?.state == .done)
        notes?.state = .failed
        try store.save(try #require(notes), for: .notes, in: dir)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.url(in: dir))) as? [String: Any])
        #expect(object["from_a_newer_kleoth"] != nil)
        let actions = try #require(object["actions"] as? [String: Any])
        #expect(Set(actions.keys) == ["slack", "notes", "command"])
        #expect(store.load(in: dir).failedActions == [.notes])
    }

    @Test func aMissingOrBrokenFileIsAnEmptyRecord() throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AfterMeetingStore()
        #expect(store.load(in: dir).isEmpty)
        try Data("{not json".utf8).write(to: store.url(in: dir))
        #expect(store.load(in: dir).isEmpty)
        // One entry that does not decode leaves the others.
        try Data(#"{"actions": {"notes": {"state": "weird"}, "command": {"state": "done", "trigger": "automatic", "attempts": 1, "queued_at": "2026-01-01T10:00:00Z"}}}"#.utf8)
            .write(to: store.url(in: dir))
        let record = store.load(in: dir)
        #expect(record[.notes] == nil)
        #expect(record[.command]?.state == .done)
    }

    @Test func linesAreOneLineAndBounded() {
        #expect(AfterMeetingText.line("  a\n\tb\u{0}  c ") == "a b c")
        let long = String(repeating: "x", count: 400)
        let cut = AfterMeetingText.line(long)
        #expect(cut.count == AfterMeetingText.lineLimit)
        #expect(cut.hasSuffix("…"))
        #expect(AfterMeetingText.lastLine(of: "first\nsecond\n\n  \n") == "second")
        #expect(AfterMeetingText.lastLine(of: "\n \n") == nil)
    }
}
