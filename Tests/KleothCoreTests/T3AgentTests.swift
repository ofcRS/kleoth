import Testing
import Foundation
@testable import KleothCore

/// Records each operation and answers with canned results in order.
final class FakeT3Remote: T3Remote, @unchecked Sendable {
    struct Call: Sendable, Equatable {
        let operation: T3Operation
        let message: String?
        let timeout: TimeInterval
    }

    private let lock = NSLock()
    private var results: [Result<ProcessResult, Error>]
    private(set) var calls: [Call] = []
    private(set) var warmed = 0

    init(_ results: [Result<ProcessResult, Error>]) { self.results = results }

    convenience init(stdout: String, stderr: String = "", status: Int32 = 0) {
        self.init([.success(ProcessResult(stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), status: status))])
    }

    func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult {
        let result: Result<ProcessResult, Error> = lock.withLock {
            calls.append(Call(operation: operation, message: message, timeout: timeout))
            return results.count > 1 ? results.removeFirst() : results[0]
        }
        return try result.get()
    }

    func warm(timeout: TimeInterval) async { lock.withLock { warmed += 1 } }
}

/// The agent step (live-check design §3.5): which `t3` call a press makes,
/// and every exit code and output shape mapped to the card's words. The
/// JSON shapes are the ones `t3` 0.1.11 printed in the 2026-12-03 probe,
/// with invented ids and text.
@Suite struct T3AgentTests {
    private let start = (project: "11111111-2222-3333-4444-555555555555", title: "Kleoth: Weekly sync", provider: String?.none, model: String?.none)
    private let completed = #"{"threadId":"mcp:aaaa-1111","runId":"run:thread:mcp%3Aaaaa-1111:ordinal:1","status":"completed","reply":"The build is green.\n\nSay: The build is green.","error":null}"#

    @Test func parsesTheWaitJSON() throws {
        let reply = try #require(T3WaitReply.parse(Data(completed.utf8)))
        #expect(reply.threadId == "mcp:aaaa-1111")
        #expect(reply.runId == "run:thread:mcp%3Aaaaa-1111:ordinal:1")
        #expect(reply.status == "completed")
        #expect(reply.reply == "The build is green.\n\nSay: The build is green.")
        #expect(reply.error == nil)
        // A warning line before the object, an error object.
        let noisy = "warning: something\n" + #"{"threadId":"t","status":"failed","reply":null,"error":{"message":"usage limit"}}"#
        #expect(T3WaitReply.parse(Data(noisy.utf8))?.error == "usage limit")
        #expect(T3WaitReply.parse(Data("No T3 Code project matches 'x'.".utf8)) == nil)
        #expect(T3WaitReply.parse(Data()) == nil)
    }

    /// Node and t3 can print around the object: warnings (text or a JSON log
    /// line) before it, more after it, the object pretty-printed, braces in
    /// its strings.
    @Test func parsesTheReplyAmidWarningLines() throws {
        let around = """
        (node:4242) ExperimentalWarning: something {"not":"json"
        {"level":"warn","error":"slow disk","msg":"cache miss"}
          \(completed)
        {"level":"info","msg":"done"}
        trailing text }
        """
        let reply = try #require(T3WaitReply.parse(Data(around.utf8)))
        #expect(reply.threadId == "mcp:aaaa-1111")
        #expect(reply.reply == "The build is green.\n\nSay: The build is green.")
        #expect(reply.error == nil)

        let pretty = """
        warning: t3 0.1.12 is available
        {
          "threadId": "mcp:pretty",
          "status": "completed",
          "reply": "Use {braces} and \\"quotes\\" }\\n{ freely.",
          "error": null
        }
        bye
        """
        let parsed = try #require(T3WaitReply.parse(Data(pretty.utf8)))
        #expect(parsed.threadId == "mcp:pretty")
        #expect(parsed.reply == "Use {braces} and \"quotes\" }\n{ freely.")
        // Only a log line: nothing to read.
        #expect(T3WaitReply.parse(Data(#"{"level":"warn","msg":"x"}"#.utf8)) == nil)
        // A truncated object.
        #expect(T3WaitReply.parse(Data(#"{"threadId":"mcp:t","reply":"cut"#.utf8)) == nil)
    }

    @Test func aThreadIdKleothCantUseMakesTheReplyUnreadable() async throws {
        let bad = #"{"threadId":"mcp:x; rm -rf ~","status":"completed","reply":"Say: Hi.","error":null}"#
        let started = try #require(await failure(FakeT3Remote(stdout: bad)))
        #expect(started.reason == .unreadable(detail: "t3 printed a thread id Kleoth can't use"))
        #expect(started.threadId == nil)
        // Also when the run failed: the id is never kept.
        let failedRun = #"{"threadId":"mcp:$(id)","status":"failed","reply":null,"error":"boom"}"#
        let failed = try #require(await failure(FakeT3Remote(stdout: failedRun, status: 1)))
        #expect(failed.threadId == nil)
        // A send stays on its own thread whatever the reply names.
        let other = #"{"threadId":"mcp:other","status":"completed","reply":"Say: Ok.","error":null}"#
        let answer = try await T3Agent(remote: FakeT3Remote(stdout: other), host: "devbox")
            .ask(message: "m", thread: "mcp:mine", start: start, timeout: 60)
        #expect(answer.threadId == "mcp:mine")
    }

    @Test func firstPressStartsAThreadWithTheMessageOnStdin() async throws {
        let remote = FakeT3Remote(stdout: completed)
        let agent = T3Agent(remote: remote, host: "devbox")
        let answer = try await agent.ask(message: "seed + question", thread: nil, start: start, timeout: 120)
        #expect(answer.threadId == "mcp:aaaa-1111")
        #expect(answer.reply.hasSuffix("Say: The build is green."))
        #expect(remote.calls == [.init(
            operation: .start(project: start.project, title: start.title, provider: nil, model: nil),
            message: "seed + question", timeout: 120
        )])
    }

    @Test func laterPressesSendToTheThread() async throws {
        let remote = FakeT3Remote(stdout: completed.replacingOccurrences(of: "ordinal:1", with: "ordinal:2"))
        let answer = try await T3Agent(remote: remote, host: "devbox")
            .ask(message: "question 2", thread: "mcp:aaaa-1111", start: start, timeout: 60)
        #expect(answer.threadId == "mcp:aaaa-1111")
        #expect(remote.calls.first?.operation == .send(thread: "mcp:aaaa-1111"))
    }

    private func failure(_ remote: FakeT3Remote, thread: String? = nil) async -> T3Agent.Failure? {
        do {
            _ = try await T3Agent(remote: remote, host: "devbox").ask(message: "m", thread: thread, start: start, timeout: 120)
            return nil
        } catch let failure as T3Agent.Failure {
            return failure
        } catch {
            return nil
        }
    }

    @Test func sshFailureIsUnreachableWithSshsOwnWords() async throws {
        let failure = try #require(await failure(FakeT3Remote(
            stdout: "", stderr: "ssh: Could not resolve hostname devbox: nodename nor servname provided\n", status: 255
        )))
        #expect(failure.reason == .unreachable(host: "devbox", detail: "ssh: Could not resolve hostname devbox: nodename nor servname provided"))
        #expect(failure.reason.description.hasPrefix("Couldn't reach devbox over SSH: ssh: Could not resolve"))
        #expect(failure.exitStatus == 255)
    }

    @Test func missingT3AndRefusalsAndWaiting() async throws {
        #expect(try #require(await failure(FakeT3Remote(stdout: "", status: 127))).reason == .notInstalled(host: "devbox"))
        #expect(!T3Failure.notInstalled(host: "x").isRetryable)

        let refused = try #require(await failure(FakeT3Remote(
            stdout: "", stderr: "No T3 Code project matches '0000'. Pass a project id or a path inside a project.\n", status: 1
        )))
        #expect(refused.reason == .refused(detail: "No T3 Code project matches '0000'. Pass a project id or a path inside a project."))
        // What t3 0.1.11 said to a start without --provider/--model in a project with no default.
        let noModel = T3Failure.refused(detail: "Pass modelSelection: the project has no default model. orchestrator_capabilities lists providers and models.")
        #expect(noModel.description.hasSuffix("set the T3 provider and model with Edit… at your agent, in Settings → Meetings or Automations."))
        #expect(LiveCheckSettings().configurationProblem == "Set the SSH host in Settings → Meetings → Agent.")
        #expect(LiveCheckSettings(host: "devbox").configurationProblem == "Set the T3 project in Settings → Meetings → Agent.")

        let waiting = try #require(await failure(FakeT3Remote(
            stdout: #"{"threadId":"mcp:w","status":"waiting","reply":"Shall I run the migration?","error":null}"#, status: 2
        )))
        #expect(waiting.reason == .waitingForAnswer(reply: "Shall I run the migration?"))
        #expect(waiting.threadId == "mcp:w")
        // Never resent: it would land as the answer to the agent's question.
        #expect(!waiting.reason.isRetryable)
        #expect(waiting.reason.description.hasPrefix("The agent asks you in T3 Code: “Shall I run the migration?” Answer it there."))
        #expect(T3Failure.waitingForAnswer(reply: nil).description.hasPrefix("The agent asked you something in T3 Code."))
    }

    @Test func aFailedRunKeepsTheThreadItMade() async throws {
        let failed = try #require(await failure(FakeT3Remote(
            stdout: #"{"threadId":"mcp:new","runId":"r","status":"failed","reply":null,"error":"Provider error"}"#, status: 1
        )))
        #expect(failed.reason == .runFailed(detail: "Provider error"))
        #expect(failed.threadId == "mcp:new")
        // Exit 0 with a non-completed status is a failure too.
        let odd = try #require(await failure(FakeT3Remote(stdout: #"{"threadId":"mcp:t","status":"interrupted","reply":""}"#)))
        #expect(odd.reason == .runFailed(detail: "status interrupted"))
    }

    @Test func unreadableOutputAndTimeouts() async throws {
        let unreadable = try #require(await failure(FakeT3Remote(stdout: "Thread started.\n")))
        #expect(unreadable.reason == .unreadable(detail: "Thread started."))
        let timedOut = try #require(await failure(FakeT3Remote([.failure(ProviderError.timedOut)]), thread: "mcp:t"))
        #expect(timedOut.reason == .timedOut(seconds: 120))
        #expect(timedOut.threadId == "mcp:t")
        #expect(timedOut.reason.description == "No answer within 120 s.")
    }

    @Test func tooLongNeverLeavesTheMac() async throws {
        let remote = FakeT3Remote(stdout: completed)
        do {
            _ = try await T3Agent(remote: remote, host: "devbox")
                .ask(message: String(repeating: "a", count: 120_001), thread: nil, start: start, timeout: 120)
            Issue.record("expected a refusal")
        } catch let failure as T3Agent.Failure {
            #expect(failure.reason.description.contains("120,000"))
        }
        #expect(remote.calls.isEmpty)
    }

    @Test func cancellationPassesThrough() async throws {
        let remote = FakeT3Remote([.failure(CancellationError())])
        await #expect(throws: CancellationError.self) {
            _ = try await T3Agent(remote: remote, host: "devbox").ask(message: "m", thread: nil, start: start, timeout: 120)
        }
    }

    @Test func checkReportsLatencyOrTheExactError() async throws {
        let ok = FakeT3Remote(stdout: "ok\n")
        _ = try await T3Agent(remote: ok, host: "devbox").check(project: "p1", timeout: 30)
        #expect(ok.calls.first?.operation == .check(project: "p1"))
        await #expect(throws: T3Failure.unreachable(host: "devbox", detail: "Permission denied (publickey).")) {
            _ = try await T3Agent(remote: FakeT3Remote(stdout: "", stderr: "Permission denied (publickey).", status: 255), host: "devbox")
                .check(project: "p1", timeout: 30)
        }
    }

    @Test func findThreadMatchesTheCleanTitleMadeDuringThisMeeting() async throws {
        // Not in creation order, as `t3 thread list --json` prints it.
        let list = #"""
        [{"threadId":"mcp:last-week","title":"Kleoth: Weekly sync","createdAt":"2026-11-26T09:05:00.000Z"},
         {"threadId":"mcp:other","title":"Other","createdAt":"2026-12-03T10:00:00.000Z"},
         {"threadId":"mcp:newest","title":"Kleoth: Weekly sync","createdAt":"2026-12-03T09:20:00.000Z"},
         {"threadId":"mcp:parked","title":"Kleoth: Weekly sync","createdAt":"2026-12-03T09:30:00Z"},
         {"threadId":"mcp:undated","title":"Kleoth: Weekly sync"},
         {"threadId":"bad id;","title":"Kleoth: Weekly sync","createdAt":"2026-12-04T09:00:00.000Z"}]
        """#
        let agent = T3Agent(remote: FakeT3Remote(stdout: list), host: "devbox")
        let meetingStart = try #require(T3Agent.date("2026-12-03T09:00:00Z"))
        #expect(await agent.findThread(
            project: "p1", title: "Kleoth: Weekly 'sync'", createdAtOrAfter: meetingStart, excluding: ["mcp:parked"], timeout: 30
        ) == "mcp:newest")
        #expect(await agent.findThread(project: "p1", title: "Kleoth: Weekly sync", createdAtOrAfter: meetingStart, timeout: 30) == "mcp:parked")
        // Last week's thread of a recurring meeting is never adopted.
        let later = try #require(T3Agent.date("2026-12-03T10:00:00Z"))
        #expect(await agent.findThread(project: "p1", title: "Kleoth: Weekly sync", createdAtOrAfter: later, timeout: 30) == nil)
        #expect(await agent.findThread(project: "p1", title: "Nothing", createdAtOrAfter: .distantPast, timeout: 30) == nil)
    }

    @Test func threadTitlesCutTheNameNeverTheDate() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 GMT
        #expect(LiveCheckValidation.threadTitle(name: "Weekly sync", startedAt: start, timeZone: .gmt) == "Kleoth: Weekly sync 2027-01-15 08:00")
        let long = String(repeating: "Quarterly planning across all regional teams ", count: 3)
        let title = LiveCheckValidation.threadTitle(name: long, startedAt: start, timeZone: .gmt)
        #expect(title.count <= 80)
        #expect(title.hasSuffix("… 2027-01-15 08:00"))
        let nextWeek = LiveCheckValidation.threadTitle(name: long, startedAt: start.addingTimeInterval(7 * 86_400), timeZone: .gmt)
        #expect(nextWeek != title)
        let second = LiveCheckValidation.threadTitle(name: long, startedAt: start, timeZone: .gmt, part: 2)
        #expect(second.count <= 80 && second.hasSuffix(" 2027-01-15 08:00 (2)"))
        #expect(LiveCheckValidation.threadTitle(name: " '\n ", startedAt: start, timeZone: .gmt) == "Kleoth: Meeting 2027-01-15 08:00")
    }

    @Test func sshRemoteBuildsArgvAndPassesStdinThroughTheRunner() async throws {
        let runner = MockProcessRunner(stdout: completed)
        let remote = try SSHT3Remote(
            settings: LiveCheckSettings(host: "devbox", project: "p1", sshOptions: "-i ~/.ssh/id_example"),
            controlDirectory: URL(fileURLWithPath: "/tmp/kleoth-ssh-test"), runner: runner
        )
        _ = try await remote.run(.send(thread: "mcp:t"), message: "hello", timeout: 90)
        let call = try #require(runner.calls.first)
        #expect(call.executable.path == "/usr/bin/ssh")
        #expect(call.stdinText == "hello")
        #expect(call.timeout == 90)
        #expect(call.arguments.contains("ControlPath=/tmp/kleoth-ssh-test/%C"))
        #expect(call.arguments.suffix(2).first == "devbox")
        #expect(call.arguments.last?.contains("'mcp:t'") == true)
        #expect(!call.arguments.joined(separator: " ").contains("hello"))
        // System folders first, then Homebrew's, for a ProxyCommand tool.
        #expect(call.environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin")
        #expect(call.arguments.contains("ClearAllForwardings=yes"))
        #expect(call.environment.keys.allSatisfy { ["HOME", "USER", "LOGNAME", "SSH_AUTH_SOCK", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "PATH"].contains($0) })
    }
}
