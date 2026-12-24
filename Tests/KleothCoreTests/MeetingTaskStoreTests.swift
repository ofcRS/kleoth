import Foundation
import Testing
@testable import KleothCore

/// `tasks.json` (redesign §5.1): which tasks of one meeting are ticked.
@Suite final class MeetingTaskStoreTests: Sendable {
    private let root: URL
    private let draft = ActionItem(owner: "Wren", task: "Send the draft to Ines", due: "Friday")
    private let glass = ActionItem(owner: "Wren", task: "Order the lamp glass")
    private let at = Date(timeIntervalSince1970: 1_767_607_200) // 2026-01-05T10:00:00Z

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-tasks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func folder() throws -> URL {
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func file(in dir: URL) -> URL { dir.appendingPathComponent("tasks.json") }

    private func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func aTickIsAKeyAndADateAndNoText() throws {
        let dir = try folder(), at = ISO8601DateFormatter().date(from: "2026-12-23T14:05:00Z")!
        try MeetingTaskStore().set(true, for: draft, at: at, in: dir)
        let text = try String(contentsOf: file(in: dir), encoding: .utf8)
        #expect(!text.contains("Ines") && !text.contains("Wren"))
        let object = try json(text)
        #expect(object["version"] as? Int == 1)
        #expect((object["tasks"] as? [[String: String]]) == [
            ["key": AfterMeetingReminders.itemKey(draft), "done_at": "2026-12-23T14:05:00Z"]])
    }

    @Test func aTickBelongsToTheTextOfTheTask() throws {
        let dir = try folder(), store = MeetingTaskStore()
        #expect(store.ticks(in: dir) == .done([]))
        try store.set(true, for: draft, at: .now, in: dir)
        let ticks = store.ticks(in: dir)
        #expect(ticks.isDone(ActionItem(owner: "Tomas", task: "send  the draft to Ines", due: nil)) == true)
        #expect(ticks.isDone(ActionItem(owner: "Wren", task: "Send the draft to Ines.", due: "Friday")) == false)
    }

    @Test(arguments: ["not json", "[1]", #"{"version":1,"tasks":{}}"#, ""])
    func aFileThatCantBeReadIsLeftAlone(_ text: String) throws {
        let dir = try folder(), url = file(in: dir)
        try Data(text.utf8).write(to: url)
        #expect(MeetingTaskStore().ticks(in: dir) == .unreadable)
        #expect(MeetingTicks.unreadable.isDone(draft) == nil)
        for done in [true, false] {
            #expect(throws: MeetingTaskStore.Failure.unreadable) {
                try MeetingTaskStore().set(done, for: draft, at: .now, in: dir)
            }
        }
        #expect(try Data(contentsOf: url) == Data(text.utf8))
    }

    @Test func untickingRemovesTheEntryAndAnEmptyFile() throws {
        let dir = try folder(), store = MeetingTaskStore()
        try store.set(true, for: draft, at: at, in: dir)
        try store.set(false, for: draft, at: at, in: dir)
        #expect(!FileManager.default.fileExists(atPath: file(in: dir).path))

        try store.set(true, for: draft, at: at, in: dir)
        try store.set(true, for: glass, at: at, in: dir)
        try store.set(false, for: draft, at: at, in: dir)
        #expect(store.ticks(in: dir) == .done([AfterMeetingReminders.itemKey(glass)]))
    }

    @Test func untickingWhereNothingWasTickedMakesNoFile() throws {
        let dir = try folder()
        try MeetingTaskStore().set(false, for: draft, at: at, in: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func whatThisVersionDoesntKnowStays() throws {
        let dir = try folder(), store = MeetingTaskStore()
        let known = AfterMeetingReminders.itemKey(glass)
        try Data(#"""
        {"version":2,"later":{"a":1},"tasks":[{"key":"\#(known)","done_at":"2026-01-01T00:00:00Z","by":"x"},{"note":"n"},"odd"]}
        """#.utf8).write(to: file(in: dir))
        #expect(store.ticks(in: dir) == .done([known]))
        try store.set(true, for: draft, at: at, in: dir)
        func check(_ entries: Int) throws {
            let object = try json(String(contentsOf: file(in: dir), encoding: .utf8))
            #expect(object["version"] as? Int == 2)
            #expect((object["later"] as? [String: Int]) == ["a": 1])
            let tasks = try #require(object["tasks"] as? [Any])
            #expect(tasks.count == entries)
            #expect(tasks.contains { ($0 as? [String: String])?["by"] == "x" })
            #expect(tasks.contains { ($0 as? [String: String]) == ["note": "n"] })
            #expect(tasks.contains { $0 as? String == "odd" })
        }
        try check(4)
        try store.set(false, for: draft, at: at, in: dir)
        try check(3)

        // Nothing ticked is left, and the file stays for what it still holds.
        try store.set(false, for: glass, at: at, in: dir)
        #expect(store.ticks(in: dir) == .done([]))
        let rest = try json(String(contentsOf: file(in: dir), encoding: .utf8))
        #expect((rest["tasks"] as? [Any])?.count == 2 && rest["later"] != nil)
    }

    @Test func tickingTwiceKeepsTheFirstDate() throws {
        let dir = try folder(), store = MeetingTaskStore()
        try store.set(true, for: draft, at: at, in: dir)
        let bytes = try Data(contentsOf: file(in: dir))
        try store.set(true, for: draft, at: at.addingTimeInterval(60), in: dir)
        #expect(try Data(contentsOf: file(in: dir)) == bytes)
    }

    @Test func aLinkIsNotFollowed() throws {
        let dir = try folder(), target = root.appendingPathComponent("elsewhere.json")
        try Data(#"{"version":1,"tasks":[]}"#.utf8).write(to: target)
        for destination in [target, root.appendingPathComponent("gone.json")] {
            try? FileManager.default.removeItem(at: file(in: dir))
            try FileManager.default.createSymbolicLink(at: file(in: dir), withDestinationURL: destination)
            #expect(MeetingTaskStore().ticks(in: dir) == .unreadable)
            #expect(throws: MeetingTaskStore.Failure.unreadable) {
                try MeetingTaskStore().set(true, for: draft, at: at, in: dir)
            }
        }
        #expect(try Data(contentsOf: target) == Data(#"{"version":1,"tasks":[]}"#.utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("gone.json").path))
    }

    @Test func aHundredAtOnce() throws {
        let dir = try folder()
        let items = (0..<100).map { ActionItem(owner: "Wren", task: "Invented task \($0)") }
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            try? MeetingTaskStore().set(true, for: items[index], at: at, in: dir)
        }
        #expect(MeetingTaskStore().ticks(in: dir) == .done(Set(items.map(AfterMeetingReminders.itemKey))))
    }

    /// A writer waits for the lock, and only then reads what it changes.
    @Test func twoWritersLoseNothing() throws {
        let dir = try folder(), store = MeetingTaskStore()
        let lock = try #require(AfterMeetingLock(dir.appendingPathComponent(MeetingTaskStore.lockName), wait: true))
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [draft, at] in
            try? store.set(true, for: draft, at: at, in: dir)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 1) == .timedOut)
        // What the holder of the lock writes meanwhile.
        let key = AfterMeetingReminders.itemKey(glass)
        try Data(#"{"version":1,"tasks":[{"key":"\#(key)"}]}"#.utf8).write(to: file(in: dir), options: .atomic)
        lock.release()
        #expect(done.wait(timeout: .now() + 10) == .success)
        #expect(store.ticks(in: dir) == .done([key, AfterMeetingReminders.itemKey(draft)]))
    }

    @Test func theFolderKeepsItsDate() throws {
        let dir = try folder()
        for done in [true, false] {
            try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: dir.path)
            try MeetingTaskStore().set(done, for: draft, at: .now, in: dir)
            #expect(try FileManager.default.attributesOfItem(atPath: dir.path)[.modificationDate] as? Date == at)
        }
    }

    @Test func aTickThatCantBeSavedThrows() throws {
        let dir = try folder()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(throws: (any Error).self) { try MeetingTaskStore().set(true, for: draft, at: at, in: dir) }
        let gone = root.appendingPathComponent("gone", isDirectory: true)
        #expect(throws: (any Error).self) { try MeetingTaskStore().set(true, for: draft, at: at, in: gone) }
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    /// One file at the root for every version of the transcript.
    @Test func versionsShareTheFile() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try library.meeting(
            "meeting-2026-01-05-100000", duration: nil, summary: LibraryFixture.summary(tldr: "The lamp is late."),
            turns: [.init(speaker: "speaker_0", start: 0, text: "Good morning")])
        try MeetingTaskStore().set(true, for: draft, at: at, in: dir)
        let bytes = try Data(contentsOf: file(in: dir))
        let store = MeetingStore(baseDir: library.root)
        try store.archiveActiveVariant(in: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path))
        #expect(try Data(contentsOf: file(in: dir)) == bytes)
        try store.activateVariant(TranscriptTier.sotaScribe, in: dir)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path))
        #expect(try Data(contentsOf: file(in: dir)) == bytes)
        try store.removeTranscription(in: dir, trash: false)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path))
        #expect(try Data(contentsOf: file(in: dir)) == bytes)
    }
}
