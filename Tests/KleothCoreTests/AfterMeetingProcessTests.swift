import Foundation
import Testing
@testable import KleothCore

/// Every after-meeting test that starts a real process, in one `.serialized`
/// suite: one child (or a handful) at a time, so they don't starve the rest
/// of the suite on a slow CI runner (a 3-core macos-26 runner timed out a
/// dictation test while 16 children spawned at once). Waits are on
/// conditions, with deadlines of 30 s or more, never tight windows.
/// Invented scripts in temporary folders only.
@Suite(.serialized) struct AfterMeetingProcessTests {
    func script(_ body: String, in dir: URL, name: String = "hook") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Whether `pid` is gone, waiting up to `seconds` (an orphan is reaped by launchd).
    static func isGone(_ pid: pid_t, within seconds: TimeInterval = 30) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// The pid a script wrote to `file`, waiting up to `seconds`.
    static func pid(in file: URL, within seconds: TimeInterval = 30) async -> pid_t? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            try? await Task.sleep(for: .milliseconds(20))
        } while Date() < end
        return nil
    }

    // MARK: Review item 1 — a timeout is a timeout, whoever wins the race

    /// Real children that die at once on SIGTERM, a few at a time and round
    /// after round (concurrent runs are when the exit-wait can win the race
    /// against the timeout task's throw: status 15 instead of a timeout).
    @Test func aTimedOutProcessAlwaysThrowsTimedOut() async {
        var statuses: [Int32] = []
        for _ in 0..<4 {
            statuses += await Self.timedOutRuns(FoundationProcessRunner(), count: 4)
        }
        #expect(statuses.isEmpty, "a timed-out run returned exit statuses \(statuses)")
    }

    /// The same race made certain: the timeout task waits a moment between
    /// SIGTERM and its throw, so the child's exit always lands first.
    @Test func aTimedOutProcessThrowsTimedOutEvenWhenItsExitLandsFirst() async {
        var runner = FoundationProcessRunner()
        runner.raceWindowForTests = 0.3
        var statuses: [Int32] = []
        for _ in 0..<3 {
            statuses += await Self.timedOutRuns(runner, count: 1)
        }
        #expect(statuses.isEmpty, "a timed-out run returned exit statuses \(statuses)")
    }

    /// `count` runs of `sleep 120` at once with a 0.1 s timeout; the exit
    /// statuses of those that did NOT report a timeout (-1: another error).
    static func timedOutRuns(_ runner: FoundationProcessRunner, count: Int) async -> [Int32] {
        await withTaskGroup(of: Int32?.self) { group in
            for _ in 0..<count {
                group.addTask {
                    do {
                        return try await runner.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["120"],
                                                    stdin: nil, environment: [:], timeout: 0.1).status
                    } catch {
                        return error as? ProviderError == .timedOut ? nil : -1
                    }
                }
            }
            var returned: [Int32] = []
            for await status in group { if let status { returned.append(status) } }
            return returned
        }
    }

    // MARK: Review item 4 — output is bounded

    @Test func outputIsCappedToItsTail() async throws {
        let runner = FoundationProcessRunner(outputLimit: 64 * 1024)
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "dd if=/dev/zero bs=65536 count=32 2>/dev/null; echo END"],    // 2 MB: trimmed many times
            stdin: nil, environment: [:], timeout: 60)
        #expect(result.status == 0)
        #expect(result.stdout.count <= 64 * 1024)
        #expect(result.stdoutText.hasSuffix("END\n"))
    }

    // MARK: Review item 3 — a timeout or the app's quit stops the command's whole group

    /// The command starts a child that ignores SIGTERM, writes its pid, and
    /// waits; the timeout must take the child too. `Process.terminate()`
    /// alone already signals a task's subtasks with SIGTERM, so only a child
    /// that ignores it shows the group's SIGKILL two seconds later (the
    /// review's `killpg` for TERM and KILL; red with the group taken out). On
    /// a busy machine the timeout can stop the shell before it has started
    /// the child (nothing to prove then), so the run is repeated with a longer
    /// timeout until the child exists: fast where the shell starts at once,
    /// still conclusive where it takes seconds.
    @Test func aTimeoutStopsWhatTheCommandStarted() async throws {
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let pidFile = tools.appendingPathComponent("child.pid")
        let hook = try script("(trap '' TERM; exec /bin/sleep 120) &\necho $! > '\(pidFile.path)'\nwait", in: tools)
        for timeout in [2.0, 10.0, 30.0] {
            try? FileManager.default.removeItem(at: pidFile)
            let result = await Task {
                try await FoundationProcessRunner().run(executable: hook, arguments: [], stdin: nil, environment: [:],
                                                        timeout: timeout, currentDirectory: nil)
            }.result
            guard case .failure(let error) = result else { Issue.record("expected a timeout, got \(result)"); return }
            #expect(error as? ProviderError == .timedOut)
            // Written before the shell was stopped, or not at all.
            guard let child = await Self.pid(in: pidFile, within: 0) else { continue }
            #expect(await Self.isGone(child), "the command's own child \(child) outlived its timeout")
            return
        }
        Issue.record("the script never started its child, even with a 30 s timeout")
    }

    @Test func theAppsQuitStopsARunningCommandAndItsChildren() async throws {
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let pidFile = tools.appendingPathComponent("child.pid")
        let hook = try script("/bin/sleep 120 &\necho $! > '\(pidFile.path)'\nwait", in: tools)
        let registry = ProcessGroupRegistry()
        let runner = FoundationProcessRunner(registry: registry)
        let run = Task {
            try await runner.run(executable: hook, arguments: [], stdin: nil, environment: [:], timeout: 120, currentDirectory: nil)
        }
        let child = try #require(await Self.pid(in: pidFile))
        #expect(registry.count == 1)
        registry.stopAll(grace: 0.5)    // what applicationWillTerminate does, synchronously
        #expect(await Self.isGone(child))
        let result = await run.result
        guard case .failure(let error) = result, error is CancellationError else {
            Issue.record("expected a cancelled run, got \(result)"); return
        }
        // Nothing new starts once the app is quitting.
        await #expect(throws: CancellationError.self) {
            try await runner.run(executable: hook, arguments: [], stdin: nil, environment: [:], timeout: 60, currentDirectory: nil)
        }
    }

    // MARK: The command against a real script (from AfterMeetingCommandTests)

    /// A real child process (an invented script in a temp folder): `$1`, the
    /// working directory, the variables, and exit 75.
    @Test func aRealScriptSeesTheFolderAndTheVariables() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let meetingDir = try AfterMeetingFixture.folder(in: library)
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let script = tools.appendingPathComponent("record-hook.sh")
        try Data("""
        #!/bin/sh
        printf '%s\\n' "$1" "$PWD" "$KLEOTH_MEETING_TITLE" "${OPENROUTER_API_KEY:-none}" "$PATH" > "$1/../hook-out.txt"
        test -f "$KLEOTH_SUMMARY_MD" || { echo "no summary.md" >&2; exit 1; }
        echo "busy, later" >&2
        exit 75
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        // summary.md exists in a real meeting; the fixture writes only JSON.
        try Data("# Invented\n".utf8).write(to: meetingDir.appendingPathComponent("summary.md"))
        let meeting = try AfterMeetingMeeting.load(from: meetingDir)
        var env = ProcessInfo.processInfo.environment
        env["OPENROUTER_API_KEY"] = "sk-invented"
        let outcome = await AfterMeetingCommand.run(script.path, on: meeting, timeoutSeconds: 60, attempt: 1, isTest: false,
                                                    runner: FoundationProcessRunner(), inherited: env)
        #expect(outcome == .transient("Exit 75: busy, later"))
        let lines = try String(contentsOf: library.root.appendingPathComponent("hook-out.txt"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // The shell's $PWD is the real path (/private/var/…), which Foundation's resolver would shorten.
        let resolved = String(cString: try #require(realpath(meetingDir.path, nil)))
        #expect(lines[0] == meetingDir.path)
        #expect(lines[1] == meetingDir.path || lines[1] == resolved, "\(lines[1])")
        #expect(lines[2] == "Invented planning")
        #expect(lines[3] == "none")
        #expect(lines[4].hasSuffix(AfterMeetingCommand.systemPath))
    }

    @Test func theTestRunsOnAnInventedSampleAndCleansUp() async throws {
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let script = tools.appendingPathComponent("check.sh")
        try Data("""
        #!/bin/sh
        test "$KLEOTH_TEST" = 1 || exit 3
        grep -q "Send the draft agenda" "$KLEOTH_SUMMARY_MD" || exit 4
        test -f "$1/transcript.md" || exit 5
        echo "$1" > "\(tools.path)/sample-dir.txt"
        echo "saw $KLEOTH_MEETING_TITLE"
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var settings = AfterMeetingSettings()
        settings.commandPath = script.path
        let outcome = await AfterMeetingSample.testCommand(settings: settings)
        #expect(outcome == .done("Exit 0"))
        let sampleDir = try String(contentsOf: tools.appendingPathComponent("sample-dir.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!FileManager.default.fileExists(atPath: sampleDir))
    }
}
