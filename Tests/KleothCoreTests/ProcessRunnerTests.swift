import Testing
import Foundation
@testable import KleothCore

/// Total CPU time (user + system) this process has consumed so far, used to
/// detect a busy-spinning dispatch source (which would burn most of a core)
/// versus normal idle behavior.
private func cpuTimeSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
    let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    return user + system
}

/// Serialized: `cpuTimeSeconds()` measures the WHOLE process, so a suite running
/// in parallel with this one would charge its own work to the busy-spin
/// assertion below.
@Suite(.serialized) struct ProcessRunnerTests {
    let runner = FoundationProcessRunner()

    @Test func capturesStdoutAndStatus() async throws {
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["hello"],
            stdin: nil, environment: [:], timeout: 60)
        #expect(result.stdoutText == "hello\n")
        #expect(result.status == 0)
    }

    @Test func feedsStdinAndCapturesStderr() async throws {
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "cat; echo oops 1>&2; exit 3"],
            stdin: Data("payload".utf8), environment: [:], timeout: 60)
        #expect(result.stdoutText == "payload")
        #expect(result.stderrText == "oops\n")
        #expect(result.status == 3)
    }

    /// A shell that writes its pid to `$0`'s file, then becomes a 120 s sleep.
    private static let sleeperScript = "echo $$ > \"$0\"; exec /bin/sleep 120"

    private static func pidFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("child.pid")
    }

    /// The timeout kills the child: it is gone, not just given up on. On a busy
    /// machine 0.3 s can stop the shell before it wrote its pid (nothing to
    /// prove then), so the run is repeated with longer timeouts until it has.
    @Test func timeoutTerminatesTheProcess() async throws {
        let pidFile = try Self.pidFile()
        defer { try? FileManager.default.removeItem(at: pidFile.deletingLastPathComponent()) }
        var child: pid_t?
        for timeout in [0.3, 5, 30] {
            try? FileManager.default.removeItem(at: pidFile)
            let started = Date()
            await #expect(throws: ProviderError.timedOut) {
                _ = try await runner.run(
                    executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", Self.sleeperScript, pidFile.path],
                    stdin: nil, environment: [:], timeout: timeout)
            }
            // A hang guard only, far under the child's 120 s.
            #expect(Date().timeIntervalSince(started) < timeout + 30)
            child = await AfterMeetingProcessTests.pid(in: pidFile, within: 0)
            if child != nil { break }
        }
        let pid = try #require(child, "the shell never wrote its pid, even with a 30 s timeout")
        #expect(await AfterMeetingProcessTests.isGone(pid), "the timed-out child \(pid) is still running")
        // Prove the runner itself is not wedged by the terminated child.
        let followUp = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["ok"],
            stdin: nil, environment: [:], timeout: 60)
        #expect(followUp.stdoutText == "ok\n")
    }

    @Test func cancellationTerminatesTheProcess() async throws {
        let pidFile = try Self.pidFile()
        defer { try? FileManager.default.removeItem(at: pidFile.deletingLastPathComponent()) }
        let task = Task {
            try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", Self.sleeperScript, pidFile.path],
                stdin: nil, environment: [:], timeout: 600)
        }
        // Cancel once the child runs, not before it starts.
        let child = try #require(await AfterMeetingProcessTests.pid(in: pidFile))
        let started = Date()
        task.cancel()
        #expect(await AfterMeetingProcessTests.isGone(child), "the cancelled child \(child) is still running")
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        // A hang guard only, far under the child's 120 s.
        #expect(Date().timeIntervalSince(started) < 30)
        // Prove the runner itself is not wedged by the cancelled child.
        let followUp = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["ok"],
            stdin: nil, environment: [:], timeout: 60)
        #expect(followUp.stdoutText == "ok\n")
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/nonexistent/tool"), arguments: [],
                stdin: nil, environment: [:], timeout: 60)
        }
    }

    /// A child that exits without reading all of stdin (an unauthenticated
    /// `claude -p` fails in milliseconds) must not deliver SIGPIPE to the
    /// test process on write — that would kill the whole test run, not just
    /// this one call.
    @Test func stdinToAnExitedChildDoesNotKillTheHost() async throws {
        let payload = Data(repeating: 0x61, count: 1 << 20)
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 0"],
            stdin: payload, environment: [:], timeout: 60)
        #expect(result.status == 0)
        // Reaching this line at all proves the host survived the write.
    }

    /// A grandchild that inherits the pipes (what `claude`/`codex` may spawn)
    /// and outlives the process we waited on must not hold `run` open until
    /// the grandchild itself exits. Proven by the grandchild still running when
    /// `run` returns, not by how fast it returned (1.1 s on a CI runner against
    /// a 3 s bound, most of it the 1 s output grace period).
    @Test func grandchildHoldingThePipeDoesNotHangRun() async throws {
        let started = Date()
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 60 & echo $!"],
            stdin: nil, environment: [:], timeout: 60)
        let elapsed = Date().timeIntervalSince(started)
        let grandchild = try #require(pid_t(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(grandchild, SIGKILL) }
        #expect(kill(grandchild, 0) == 0, "run waited for the grandchild to exit")
        // Not the grandchild's 60 s (wide on purpose, for a shared CI runner).
        #expect(elapsed < 30)
    }

    /// A payload bigger than the pipe's buffer (64 KiB) to a child that never
    /// reads stdin must not block the write past the deadline — `start`
    /// returns immediately and the write happens off the caller's thread.
    @Test func oversizedStdinToASleepingChildStillTimesOut() async throws {
        let payload = Data(repeating: 0x61, count: 1 << 20)
        let started = Date()
        await #expect(throws: ProviderError.timedOut) {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 120"],
                stdin: payload, environment: [:], timeout: 0.5)
        }
        // A blocked write would hold the run until the child's 120 s sleep ends;
        // a hang guard only (a loaded CI runner stalls tests for 17 s).
        #expect(Date().timeIntervalSince(started) < 30)
    }

    /// A timed-out run must disarm its pipe readers deterministically, not
    /// merely "eventually" — a pending EOF landing after the collectors were
    /// released used to leave a dispatch source re-arming in a tight loop.
    /// Proven two ways: the runner still works right after, and CPU usage
    /// stays near idle (a busy spin burns most of a core, not a fraction of
    /// one). The CPU is the WHOLE process's, and other suites run alongside
    /// this one: their bursts can fill any one window on a busy machine (it
    /// failed 1 run in 8 with every core hogged and no after-meeting test in
    /// the run). A spin never lets up, so the check passes on the first
    /// quiet half-second of up to sixty (30 s: a loaded CI runner stays busy
    /// for 17 s and more), at the same 30%-of-a-core bound.
    @Test func timedOutRunLeavesNoArmedReaders() async throws {
        await #expect(throws: ProviderError.timedOut) {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo partial; sleep 30"],
                stdin: nil, environment: [:], timeout: 0.3)
        }
        try await Task.sleep(for: .milliseconds(300))

        var windows: [Double] = []
        for _ in 0..<60 {
            let cpuBefore = cpuTimeSeconds()
            try await Task.sleep(for: .milliseconds(500))
            windows.append(cpuTimeSeconds() - cpuBefore)
            if windows.last! < 0.15 { break }
        }
        #expect(windows.last! < 0.15, "no quiet half-second: CPU per window \(windows)")

        let followUp = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["ok"],
            stdin: nil, environment: [:], timeout: 60)
        #expect(followUp.stdoutText == "ok\n")
    }
}
