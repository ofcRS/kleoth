import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// One meeting's presses (live-check design §3.4–§3.6) against a scripted
/// T3: which call each press makes, what it carries, what Retry resends, what
/// `live-help.json` keeps. Invented meetings and speech.
@Suite struct LiveCheckSessionTests {
    final class ScriptedRemote: T3Remote, @unchecked Sendable {
        struct Call: Sendable {
            let operation: T3Operation
            let message: String?
            let timeout: TimeInterval
        }
        private let lock = NSLock()
        private var script: [Result<ProcessResult, Error>]
        private var _calls: [Call] = []
        /// When set, the first `run` waits here until `open()`.
        private var gate: CheckedContinuation<Void, Never>?
        private var gated: Bool

        init(_ script: [Result<ProcessResult, Error>], gateFirstCall: Bool = false) {
            self.script = script
            gated = gateFirstCall
        }

        var calls: [Call] { lock.withLock { _calls } }

        func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult {
            let wait = lock.withLock { () -> Bool in
                _calls.append(Call(operation: operation, message: message, timeout: timeout))
                defer { gated = false }
                return gated
            }
            if wait { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
            let next: Result<ProcessResult, Error> = lock.withLock { script.removeFirst() }
            return try next.get()
        }

        func open() {
            lock.withLock {
                gate?.resume()
                gate = nil
            }
        }

        var isWaiting: Bool { lock.withLock { gate != nil } }

        func warm(timeout: TimeInterval) async {}
    }

    static func reply(_ thread: String, _ text: String) -> Result<ProcessResult, Error> {
        let json = try! JSONSerialization.data(withJSONObject: ["threadId": thread, "status": "completed", "reply": text, "error": NSNull()])
        return .success(ProcessResult(stdout: json, stderr: Data(), status: 0))
    }

    static func list(_ threads: [(id: String, title: String, created: String)]) -> Result<ProcessResult, Error> {
        let array = threads.map { ["threadId": $0.id, "title": $0.title, "createdAt": $0.created] }
        return .success(ProcessResult(stdout: try! JSONSerialization.data(withJSONObject: array), stderr: Data(), status: 0))
    }

    private static let startedAt = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 GMT
    private static let title = "Kleoth: Roadmap review 2027-01-15 08:00"
    private let settings = LiveCheckSettings(enabled: true, host: "devbox", project: "11111111-2222-3333-4444-555555555555")
    private let meeting = LiveCheckMeeting(title: "Roadmap review", startedAt: startedAt, timeZone: .gmt)

    private func session(dir: URL? = nil) -> LiveCheckSession {
        LiveCheckSession(threadName: "Roadmap review", startedAt: Self.startedAt, timeZone: .gmt, meetingDir: dir)
    }

    private func press(_ remote: ScriptedRemote, _ settings: LiveCheckSettings? = nil) -> LiveCheckSession.Press {
        LiveCheckSession.Press(settings: settings ?? self.settings, meeting: meeting, agent: T3Agent(remote: remote, host: "devbox"))
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private let lines = [
        LiveCheckLine(start: 10, speaker: .them, text: "Is the import job still failing?"),
        LiveCheckLine(start: 200, speaker: .you, text: "Let me check that."),
        LiveCheckLine(start: 330, speaker: .them, text: "And did the retry land?"),
        LiveCheckLine(start: 420, speaker: .them, text: "What about the backfill?"),
    ]

    @Test func firstPressStartsWithTheSeedLaterOnesSendTheDelta() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([Self.reply("mcp:t1", "It failed at 02:00.\nSay: Yes, it failed overnight."), Self.reply("mcp:t1", "Say: It landed.")])
        let session = session(dir: dir)
        let stages = StageLog()

        let first = try await session.check(.lines(lines, now: 250), press: press(remote)) { await stages.add($0) }
        #expect(first.threadId == "mcp:t1")
        #expect(first.answer.say == "Yes, it failed overnight.")
        #expect(first.entry.startedThread)
        #expect(await stages.all == [.asking])
        guard case .start(let project, let title, nil, nil) = remote.calls[0].operation else {
            Issue.record("expected a start: \(remote.calls[0].operation)")
            return
        }
        #expect(project == settings.project)
        #expect(title == Self.title)
        let seed = try #require(remote.calls[0].message)
        #expect(seed.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(seed.contains(">>> QUESTION | [00:10] Them: Is the import job still failing?"))
        #expect(!seed.contains("And did the retry land?"))

        let second = try await session.check(.lines(lines, now: 340), press: press(remote)) { _ in }
        #expect(remote.calls[1].operation == .send(thread: "mcp:t1"))
        let delta = try #require(remote.calls[1].message)
        #expect(!delta.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(!delta.contains("Is the import job"))
        #expect(delta.contains(">>> QUESTION | [05:30] Them: And did the retry land?"))
        #expect(second.entry.number == 2)
        #expect(!second.entry.startedThread)

        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threads == ["mcp:t1"])
        #expect(log.checks.map(\.threadId) == ["mcp:t1", "mcp:t1"])
        #expect(log.checks.map(\.outcome) == ["answered", "answered"])
        #expect(log.checks.map(\.charactersSent) == [seed.count, delta.count])
    }

    /// Window, deadline and the card time are read at each press; only the
    /// connection settings bind the thread. A new host, project, model or
    /// ssh options start a new thread, and the record keeps both.
    @Test func onlyAConnectionChangeStartsANewThread() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([
            Self.reply("mcp:t1", "Say: One."), Self.reply("mcp:t1", "Say: Two."), Self.reply("mcp:t2", "Say: Three."),
        ])
        let session = session(dir: dir)
        _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }

        var tweaked = settings
        tweaked.windowSeconds = 60
        tweaked.deadlineSeconds = 45
        tweaked.cardSeconds = 120
        tweaked.contextFile = "~/elsewhere.md"
        let second = try await session.check(.lines(lines, now: 340), press: press(remote, tweaked)) { _ in }
        #expect(remote.calls[1].operation == .send(thread: "mcp:t1"))
        #expect(remote.calls[1].timeout == 45)
        #expect(second.entry.windowStart == 280)   // the new 60 s window

        var moved = tweaked
        moved.host = "otherbox"
        let third = try await session.check(.lines(lines, now: 430), press: press(remote, moved)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[2].operation else {
            Issue.record("expected a start on the new connection")
            return
        }
        #expect(title == Self.title + " (2)")
        // The new thread has seen nothing: the seed carries the whole window.
        #expect(remote.calls[2].message?.contains("RULES FOR THIS WHOLE THREAD") == true)
        #expect(third.entry.number == 1)
        #expect(await session.threads == ["mcp:t1", "mcp:t2"])
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threads == ["mcp:t1", "mcp:t2"])
        #expect(log.checks.map(\.threadId) == ["mcp:t1", "mcp:t1", "mcp:t2"])
    }

    @Test func retryResendsTheSameQuestionWithoutANewTranscription() async throws {
        let remote = ScriptedRemote([
            .success(ProcessResult(stdout: Data(), stderr: Data("ssh: connect to host devbox port 22: Operation timed out\n".utf8), status: 255)),
            Self.reply("mcp:t9", "Say: Done."),
        ])
        let session = session()
        do {
            _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
            Issue.record("expected a failure")
        } catch let failure as LiveCheckSession.Failure {
            #expect(failure.canRetry)
            #expect(failure.reason.hasPrefix("Couldn't reach devbox over SSH"))
            #expect(failure.entry?.outcome == "unreachable")
        }
        #expect(await session.canResend(on: settings.connection))
        var other = settings
        other.model = "m"
        other.provider = "p"
        #expect(!(await session.canResend(on: other.connection)))
        #expect(await session.ledger.sentChecks == 0)
        let outcome = try await session.retry(press: press(remote)) { _ in }
        #expect(outcome.entry.isRetry)
        #expect(remote.calls.count == 2)
        // Still a start: the first attempt never reached T3. The same
        // message, under a fresh quote code (every message draws its own).
        let masked = { (text: String?) in text?.replacingOccurrences(of: "[0-9a-f]{12}", with: "<code>", options: .regularExpression) }
        #expect(masked(remote.calls[1].message) == masked(remote.calls[0].message))
        #expect(remote.calls[1].message != remote.calls[0].message)
        if case .start = remote.calls[1].operation {} else { Issue.record("expected a start") }
        #expect(await session.ledger.sentChecks == 1)
        #expect(!(await session.canResend(on: settings.connection)))
    }

    @Test func aTimedOutStartAdoptsTheThreadItMadeSoRetrySendsToIt() async throws {
        let remote = ScriptedRemote([
            .failure(ProviderError.timedOut),
            Self.list([("mcp:made", Self.title, "2027-01-15T08:04:00.000Z"), ("mcp:old", Self.title, "2027-01-08T08:04:00.000Z")]),
            Self.reply("mcp:made", "Say: Fine."),
        ])
        let session = session()
        await #expect(throws: LiveCheckSession.Failure.self) {
            _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        }
        #expect(await session.threadId == "mcp:made")
        if case .list = remote.calls[1].operation {} else { Issue.record("expected a list") }
        _ = try await session.retry(press: press(remote)) { _ in }
        #expect(remote.calls[2].operation == .send(thread: "mcp:made"))
        let resent = try #require(remote.calls[2].message)
        #expect(resent.hasPrefix("(Asked again"))
        #expect(!resent.contains("RULES FOR THIS WHOLE THREAD"))
    }

    @Test func aFailedRunKeepsItsThreadAndMissingT3CannotRetry() async throws {
        let failedRun = #"{"threadId":"mcp:f","status":"failed","reply":null,"error":"Provider error"}"#
        let remote = ScriptedRemote([
            .success(ProcessResult(stdout: Data(failedRun.utf8), stderr: Data(), status: 1)),
            .success(ProcessResult(stdout: Data(), stderr: Data(), status: 127)),
        ])
        let session = session()
        _ = try? await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        #expect(await session.threadId == "mcp:f")
        do {
            _ = try await session.retry(press: press(remote)) { _ in }
        } catch let failure as LiveCheckSession.Failure {
            #expect(!failure.canRetry)
            #expect(failure.reason.contains("isn't installed"))
        }
        #expect(!(await session.canResend(on: settings.connection)))
    }

    @Test func aClosedAskIsRecordedAsCancelledAndCommitsNothing() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([.failure(CancellationError())])
        let session = session(dir: dir)
        await #expect(throws: CancellationError.self) {
            _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        }
        #expect(LiveCheckRecordStore(meetingDir: dir).load()?.checks.last?.outcome == "cancelled")
        #expect(await session.ledger.sentChecks == 0)
        #expect(await session.threadId == nil)
    }

    /// Closing the card during the first "Asking…" kills ssh, not the run
    /// on the VM: the thread may exist. The next press looks it up by its
    /// exact title (made during this meeting) and continues it, sending
    /// only what the killed seed did not carry.
    @Test func aStartClosedMidwayIsContinuedByTheNextPress() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([
            .failure(CancellationError()),
            Self.list([("mcp:orphan", Self.title, "2027-01-15T08:04:10Z"), ("mcp:lastweek", Self.title, "2027-01-08T08:04:10Z")]),
            Self.reply("mcp:orphan", "Say: It landed."),
        ])
        let session = session(dir: dir)
        _ = try? await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        let next = try await session.check(.lines(lines, now: 340), press: press(remote)) { _ in }
        if case .list = remote.calls[1].operation {} else { Issue.record("expected a lookup first: \(remote.calls[1].operation)") }
        #expect(remote.calls[2].operation == .send(thread: "mcp:orphan"))
        let message = try #require(remote.calls[2].message)
        #expect(message.contains("Only what was said since check 1"))
        #expect(!message.contains("Is the import job"))
        #expect(next.entry.number == 2)
        #expect(next.entry.adoptedThread == true)
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threads == ["mcp:orphan"])
        #expect(log.checks.map(\.outcome) == ["cancelled", "answered"])
    }

    @Test func aStartClosedBeforeT3MadeAThreadStartsAFreshOne() async throws {
        let remote = ScriptedRemote([
            .failure(CancellationError()),
            Self.list([("mcp:lastweek", Self.title, "2027-01-08T08:04:10Z")]),
            Self.reply("mcp:new", "Say: Ok."),
        ])
        let session = session()
        _ = try? await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        let next = try await session.check(.lines(lines, now: 340), press: press(remote)) { _ in }
        if case .start = remote.calls[2].operation {} else { Issue.record("expected a start") }
        #expect(next.threadId == "mcp:new")
        #expect(next.entry.adoptedThread == nil)
    }

    /// Exit 2: the agent waits for the user. No Retry (a resend would be its
    /// answer); the thread is left to the user and the next press starts a
    /// new one, never adopting the waiting one.
    @Test func anAgentWaitingForTheUserIsLeftAloneAndTheNextPressStartsANewThread() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let waiting = #"{"threadId":"mcp:asks","status":"waiting","reply":"Shall I restart the worker?","error":null}"#
        let remote = ScriptedRemote([
            Self.reply("mcp:asks", "Say: One."),
            .success(ProcessResult(stdout: Data(waiting.utf8), stderr: Data(), status: 2)),
            Self.reply("mcp:fresh", "Say: Two."),
        ])
        let session = session(dir: dir)
        _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        do {
            _ = try await session.check(.lines(lines, now: 340), press: press(remote)) { _ in }
            Issue.record("expected the agent to be waiting")
        } catch let failure as LiveCheckSession.Failure {
            #expect(!failure.canRetry)
            #expect(failure.reason.contains("Shall I restart the worker?"))
            #expect(failure.entry?.outcome == "waiting")
            #expect(failure.entry?.threadId == "mcp:asks")
        }
        #expect(!(await session.canResend(on: settings.connection)))
        #expect(await session.threadId == nil)

        _ = try await session.check(.lines(lines, now: 430), press: press(remote)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[2].operation else {
            Issue.record("expected a new thread, not a send to the waiting one: \(remote.calls[2].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
        #expect(remote.calls[2].message?.contains("RULES FOR THIS WHOLE THREAD") == true)
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threads == ["mcp:asks", "mcp:fresh"])
    }

    /// A press that arrives while another still unwinds (closed, its ssh
    /// being killed) waits for it: the two never interleave.
    @Test func pressesRunOneAtATime() async throws {
        let remote = ScriptedRemote([Self.reply("mcp:t1", "Say: One."), Self.reply("mcp:t1", "Say: Two.")], gateFirstCall: true)
        let session = session()
        let press = press(remote)
        let lines = lines
        let first = Task { try await session.check(.lines(lines, now: 250), press: press) { _ in } }
        while !remote.isWaiting { await Task.yield() }
        let second = Task { try await session.check(.lines(lines, now: 340), press: press) { _ in } }
        for _ in 0..<50 { await Task.yield() }
        #expect(remote.calls.count == 1)   // the second press has not reached T3
        remote.open()
        _ = try await first.value
        _ = try await second.value
        #expect(remote.calls.map(\.operation) == [
            .start(project: settings.project, title: Self.title, provider: nil, model: nil), .send(thread: "mcp:t1"),
        ])
    }

    @Test func contextFileIsReadCappedAndOptional() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("context.md")
        try String(repeating: "ä", count: 30_000).write(to: file, atomically: true, encoding: .utf8)
        let read = try #require(LiveCheckSession.contextFile(file.path))
        #expect(read.name == "context.md")
        #expect(read.text.count >= LiveCheckPrompt.contextFileLimit)
        #expect(LiveCheckSession.contextFile("") == nil)
        #expect(LiveCheckSession.contextFile(dir.appendingPathComponent("missing.md").path) == nil)
    }

    /// The read stops at 80,000 bytes; with 3-byte characters that cut falls
    /// inside one (80,000 = 3 × 26,666 + 2), which used to drop the file.
    @Test func aLongContextFileInThreeByteCharactersIsCutOnACharacter() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notes.md")
        try String(repeating: "€", count: 30_000).write(to: file, atomically: true, encoding: .utf8)
        let read = try #require(LiveCheckSession.contextFile(file.path))
        #expect(read.text.count == 26_666)
        #expect(read.text.allSatisfy { $0 == "€" })
        // A 4-byte character split, and bytes that are not UTF-8 at all.
        let emoji = Data("ab🙂".utf8).dropLast(1)
        #expect(LiveCheckSession.decodeUTF8Prefix(emoji) == "ab")
        #expect(LiveCheckSession.decodeUTF8Prefix(Data([0x61, 0xFF, 0xFE, 0x62, 0xFF])).hasPrefix("a"))
    }
}

actor StageLog {
    private(set) var all: [LiveCheckSession.Stage] = []
    func add(_ stage: LiveCheckSession.Stage) { all.append(stage) }
}
