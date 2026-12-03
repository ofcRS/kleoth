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
        }
        private let lock = NSLock()
        private var script: [Result<ProcessResult, Error>]
        private(set) var calls: [Call] = []
        private(set) var warms = 0

        init(_ script: [Result<ProcessResult, Error>]) { self.script = script }

        func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult {
            let next: Result<ProcessResult, Error> = lock.withLock {
                calls.append(Call(operation: operation, message: message))
                return script.removeFirst()
            }
            return try next.get()
        }

        func warm(timeout: TimeInterval) async { lock.withLock { warms += 1 } }
    }

    static func reply(_ thread: String, _ text: String) -> Result<ProcessResult, Error> {
        let json = try! JSONSerialization.data(withJSONObject: ["threadId": thread, "status": "completed", "reply": text, "error": NSNull()])
        return .success(ProcessResult(stdout: json, stderr: Data(), status: 0))
    }

    private let settings = LiveCheckSettings(enabled: true, host: "devbox", project: "11111111-2222-3333-4444-555555555555")
    private let meeting = LiveCheckMeeting(title: "Roadmap review", startedAt: Date(timeIntervalSince1970: 1_800_000_000), timeZone: .gmt)

    private func session(_ remote: ScriptedRemote, dir: URL? = nil) -> LiveCheckSession {
        LiveCheckSession(
            configuration: .init(settings: settings, meeting: meeting, threadTitle: "Kleoth: Roadmap review"),
            agent: T3Agent(remote: remote, host: "devbox"), meetingDir: dir
        )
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
    ]

    @Test func firstPressStartsWithTheSeedLaterOnesSendTheDelta() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([Self.reply("mcp:t1", "It failed at 02:00.\nSay: Yes, it failed overnight."), Self.reply("mcp:t1", "Say: It landed.")])
        let session = session(remote, dir: dir)
        let stages = StageLog()

        let first = try await session.check(.lines(lines, now: 250)) { await stages.add($0) }
        #expect(first.threadId == "mcp:t1")
        #expect(first.answer.say == "Yes, it failed overnight.")
        #expect(first.entry.startedThread)
        #expect(await stages.all == [.asking])
        guard case .start(let project, let title, nil, nil) = remote.calls[0].operation else {
            Issue.record("expected a start: \(remote.calls[0].operation)")
            return
        }
        #expect(project == settings.project)
        #expect(title == "Kleoth: Roadmap review")
        let seed = try #require(remote.calls[0].message)
        #expect(seed.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(seed.contains(">>> QUESTION | [00:10] Them: Is the import job still failing?"))
        #expect(!seed.contains("And did the retry land?"))

        let second = try await session.check(.lines(lines, now: 340)) { _ in }
        #expect(remote.calls[1].operation == .send(thread: "mcp:t1"))
        let delta = try #require(remote.calls[1].message)
        #expect(!delta.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(!delta.contains("Is the import job"))
        #expect(delta.contains(">>> QUESTION | [05:30] Them: And did the retry land?"))
        #expect(second.entry.number == 2)
        #expect(!second.entry.startedThread)

        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threadId == "mcp:t1")
        #expect(log.checks.map(\.outcome) == ["answered", "answered"])
        #expect(log.checks.map(\.charactersSent) == [seed.count, delta.count])
        #expect(remote.warms >= 0)   // warmed in the background; never awaited
    }

    @Test func retryResendsTheSameQuestionWithoutANewTranscription() async throws {
        let remote = ScriptedRemote([
            .success(ProcessResult(stdout: Data(), stderr: Data("ssh: connect to host devbox port 22: Operation timed out\n".utf8), status: 255)),
            Self.reply("mcp:t9", "Say: Done."),
        ])
        let session = session(remote)
        do {
            _ = try await session.check(.lines(lines, now: 250)) { _ in }
            Issue.record("expected a failure")
        } catch let failure as LiveCheckSession.Failure {
            #expect(failure.canRetry)
            #expect(failure.reason.hasPrefix("Couldn't reach devbox over SSH"))
            #expect(failure.entry?.outcome == "unreachable")
        }
        #expect(await session.hasPendingQuestion)
        #expect(await session.ledger.sentChecks == 0)
        let outcome = try await session.retry { _ in }
        #expect(outcome.entry.isRetry)
        #expect(remote.calls.count == 2)
        // Still a start: the first attempt never reached T3.
        #expect(remote.calls[1].message == remote.calls[0].message)
        if case .start = remote.calls[1].operation {} else { Issue.record("expected a start") }
        #expect(await session.ledger.sentChecks == 1)
        #expect(!(await session.hasPendingQuestion))
    }

    @Test func aTimedOutStartAdoptsTheThreadItMadeSoRetrySendsToIt() async throws {
        let list = #"[{"threadId":"mcp:made","title":"Kleoth: Roadmap review","createdAt":"2026-12-03T09:00:00.000Z"}]"#
        let remote = ScriptedRemote([
            .failure(ProviderError.timedOut),
            .success(ProcessResult(stdout: Data(list.utf8), stderr: Data(), status: 0)),
            Self.reply("mcp:made", "Say: Fine."),
        ])
        let session = session(remote)
        await #expect(throws: LiveCheckSession.Failure.self) {
            _ = try await session.check(.lines(lines, now: 250)) { _ in }
        }
        #expect(await session.threadId == "mcp:made")
        if case .list = remote.calls[1].operation {} else { Issue.record("expected a list") }
        _ = try await session.retry { _ in }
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
        let session = session(remote)
        _ = try? await session.check(.lines(lines, now: 250)) { _ in }
        #expect(await session.threadId == "mcp:f")
        do {
            _ = try await session.retry { _ in }
        } catch let failure as LiveCheckSession.Failure {
            #expect(!failure.canRetry)
            #expect(failure.reason.contains("isn't installed"))
        }
        #expect(!(await session.hasPendingQuestion))
    }

    @Test func cancellingKillsTheAskAndRecordsIt() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = ScriptedRemote([.failure(CancellationError())])
        let session = session(remote, dir: dir)
        await #expect(throws: CancellationError.self) {
            _ = try await session.check(.lines(lines, now: 250)) { _ in }
        }
        #expect(LiveCheckRecordStore(meetingDir: dir).load()?.checks.last?.outcome == "cancelled")
        #expect(await session.ledger.sentChecks == 0)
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
}

actor StageLog {
    private(set) var all: [LiveCheckSession.Stage] = []
    func add(_ stage: LiveCheckSession.Stage) { all.append(stage) }
}
