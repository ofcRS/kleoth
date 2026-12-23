import Foundation
import Testing
@testable import KleothCore

/// `status.json` (redesign §5.2): the failure and the missing microphone one meeting remembers.
@Suite final class MeetingStatusStoreTests: Sendable {
    private let store = MeetingStatusStore()
    private let dir: URL
    private let at = Date(timeIntervalSince1970: 1_767_607_200) // 2026-01-05T10:00:00Z
    private var file: URL { dir.appendingPathComponent(MeetingStatusStore.fileName) }

    init() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    private func touch(_ name: String, _ date: Date) throws {
        let url = dir.appendingPathComponent(name)
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func whatIsWrittenIsTheDocumentedShape() throws {
        try store.recordFailure(.transcription, message: "ElevenLabs: no credit left", engine: .cloud, at: at, in: dir)
        try store.recordMissingMicrophone(in: dir)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["missing_lanes"] as? [String] == ["mic"])
        let failure = try #require(object["failure"] as? [String: Any])
        #expect(failure["step"] as? String == "transcription")
        #expect(failure["engine"] as? String == "cloud")
        #expect(failure["message"] as? String == "ElevenLabs: no credit left")
        #expect(failure["at"] as? String == "2026-01-05T10:00:00Z")
        #expect(failure["dismissed_at"] == nil && failure["not_sent"] == nil)
        #expect(store.load(in: dir).failure?.at == at)

        try store.recordFailure(.summary, message: "x", notSent: true, at: at, in: dir)
        let held = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((held["failure"] as? [String: Any])?["not_sent"] as? Bool == true)
        try store.dismissFailure(at: at, in: dir)
        #expect(store.load(in: dir).failure?.notSent == true)
    }

    @Test func aFailureOlderThanWhatItsStepMakesIsIgnored() throws {
        for (step, name) in [(MeetingFailureStep.summary, "summary.json"), (.transcription, "transcript.json"), (.audio, "transcript.json")] {
            try store.recordFailure(step, message: "x", at: at, in: dir)
            try touch(name, at.addingTimeInterval(1))
            #expect(store.load(in: dir).failure == nil)
            try touch(name, at.addingTimeInterval(-60))
            #expect(store.load(in: dir).failure?.step == step)
            try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    @Test func aFailureInTheSameSecondAsItsFileStillCounts() throws {
        try store.recordFailure(.summary, message: "x", at: at, in: dir)
        try touch("summary.json", at.addingTimeInterval(0.4))
        #expect(store.load(in: dir).failure?.step == .summary)
    }

    @Test func dismissingIsKept() throws {
        try store.recordFailure(.transcription, message: "x", at: at, in: dir)
        try store.dismissFailure(at: at.addingTimeInterval(5), in: dir)
        #expect(MeetingStatusStore().load(in: dir).failure?.dismissedAt == at.addingTimeInterval(5))
    }

    @Test func aFileThatIsNotAnObjectIsNeverWrittenOver() throws {
        try Data("[1, 2".utf8).write(to: file)
        #expect(store.load(in: dir) == MeetingStatus())
        #expect(throws: MeetingStatusStore.Failure.unreadable) { try store.recordFailure(.summary, message: "x", at: at, in: dir) }
        try store.clearFailure(in: dir)
        #expect(try Data(contentsOf: file) == Data("[1, 2".utf8))
    }

    @Test func aLinkIsNotFollowed() throws {
        let target = dir.appendingPathComponent("elsewhere.json")
        try Data(#"{"missing_lanes":[]}"#.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(store.load(in: dir) == MeetingStatus())
        #expect(throws: MeetingStatusStore.Failure.unreadable) { try store.recordMissingMicrophone(in: dir) }
        #expect(try Data(contentsOf: target) == Data(#"{"missing_lanes":[]}"#.utf8))
    }

    @Test func unknownKeysAndStepsAreKept() throws {
        try Data(#"{"version":2,"later":{"a":1},"missing_lanes":["desk"],"failure":{"step":"upload","message":"m","at":"2026-01-05T10:00:00Z"}}"#.utf8).write(to: file)
        #expect(store.load(in: dir).failure == nil)
        try store.recordMissingMicrophone(in: dir)
        try store.clearFailure([.summary], in: dir)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["version"] as? Int == 2)
        #expect((object["later"] as? [String: Int]) == ["a": 1])
        #expect(object["missing_lanes"] as? [String] == ["desk", "mic"])
        #expect((object["failure"] as? [String: Any])?["step"] as? String == "upload")
    }

    @Test func theMessageIsScrubbed() throws {
        try store.recordFailure(.summary, message: "first line\nBearer abc.def failed for wren@example.test", at: at, in: dir)
        let message = try #require(store.load(in: dir).failure?.message)
        #expect(!message.contains("abc.def") && !message.contains("@") && !message.contains("first line"))
        try store.recordFailure(.summary, message: " \n ", at: at, in: dir)
        #expect(store.load(in: dir).failure?.message == "No reason given.")
        try store.recordFailure(.summary, message: "No credit left on the account. " + String(repeating: "long ", count: 200), at: at, in: dir)
        let long = try #require(store.load(in: dir).failure?.message)
        #expect(long.count <= 300 && long.hasPrefix("No credit left on the account."))
    }

    @Test func aFailureCanBeKeptAfterARewrite() throws {
        try store.recordFailure(.summary, message: "x", at: at, in: dir)
        let failure = try #require(store.load(in: dir).failure)
        try touch("summary.json", at.addingTimeInterval(3600.5))
        #expect(store.load(in: dir).failure == nil)
        try store.keepFailure(failure, in: dir)
        #expect(store.load(in: dir).failure?.message == "x")
    }

    @Test func clearingLeavesNoEmptyFileAndNoLockWhereThereWasNone() throws {
        try store.clearFailure(in: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        try store.recordFailure(.summary, message: "x", at: at, in: dir)
        try store.clearFailure([.transcription], in: dir)
        #expect(store.load(in: dir).failure != nil)
        try store.clearFailure([.summary], in: dir)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// History orders a meeting without a start time by its folder's date.
    @Test func theFolderKeepsItsDate() throws {
        func folderDate() throws -> Date? {
            try FileManager.default.attributesOfItem(atPath: dir.path)[.modificationDate] as? Date
        }
        let writes: [() throws -> Void] = [
            { try self.store.recordMissingMicrophone(in: self.dir) },
            { try self.store.recordFailure(.summary, message: "x", at: self.at, in: self.dir) },
            { try self.store.dismissFailure(at: self.at, in: self.dir) },
            { try self.store.clearFailure(in: self.dir) },
        ]
        for write in writes {
            try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: dir.path)
            try write()
            #expect(try folderDate() == at)
        }
    }

    @Test func aFolderThatCannotBeWrittenThrows() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(throws: (any Error).self) { try store.recordFailure(.summary, message: "x", at: at, in: dir) }
    }

    /// A writer waits for the lock, and only then reads what it changes.
    @Test func twoWritersLoseNothing() throws {
        let lock = try #require(AfterMeetingLock(dir.appendingPathComponent(MeetingStatusStore.lockName), wait: true))
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [store, dir, at] in
            try? store.recordFailure(.summary, message: "x", at: at, in: dir)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 1) == .timedOut)
        // What the holder of the lock writes meanwhile.
        try Data(#"{"version":1,"missing_lanes":["mic"]}"#.utf8).write(to: file, options: .atomic)
        lock.release()
        #expect(done.wait(timeout: .now() + 10) == .success)
        #expect(store.load(in: dir).failure != nil && store.load(in: dir).microphoneMissing)
    }

    @Test func unknownKeysOfAFailureAreKept() throws {
        try Data(#"{"failure":{"step":"summary","message":"m","at":"2026-01-05T10:00:00Z","later":1}}"#.utf8).write(to: file)
        try store.dismissFailure(at: at, in: dir)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((object["failure"] as? [String: Any])?["later"] as? Int == 1)
        #expect(store.load(in: dir).failure?.dismissedAt == at)
    }

    /// A failure recorded while a file was rewritten is not replaced by the one from before.
    @Test func keepingAnOlderFailureLeavesANewerOne() throws {
        try store.recordFailure(.summary, message: "old", at: at, in: dir)
        let old = try #require(store.load(in: dir).failure)
        try store.recordFailure(.summary, message: "new", at: at.addingTimeInterval(60), in: dir)
        try touch("summary.json", at.addingTimeInterval(30))
        try store.keepFailure(old, in: dir)
        #expect(store.load(in: dir).failure?.at == at.addingTimeInterval(60))
        #expect(store.load(in: dir).failure?.message == "new")
    }
}
