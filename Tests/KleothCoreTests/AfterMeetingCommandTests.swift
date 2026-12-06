import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingCommandTests {
    let inherited = [
        "HOME": "/Users/invented", "USER": "invented", "LANG": "en_US.UTF-8", "TMPDIR": "/tmp/",
        "PATH": "/usr/bin:/bin", "OPENROUTER_API_KEY": "sk-invented", "ELEVENLABS_API_KEY": "el-invented",
        "SSH_AUTH_SOCK": "/tmp/agent.sock", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib",
    ]

    @Test func theEnvironmentIsTheDocumentedOneAndNothingElse() {
        let meeting = AfterMeetingFixture.meeting(title: "Invented \"planning\"\nsecond line")
        let env = AfterMeetingCommand.environment(for: meeting, attempt: 2, isTest: false, inherited: inherited)
        let dir = meeting.directory.path
        #expect(env["KLEOTH_EVENT"] == "summary.ready")
        #expect(env["KLEOTH_MEETING_DIR"] == dir)
        #expect(env["KLEOTH_MEETING_ID"] == "meeting-2026-01-01-100000")
        #expect(env["KLEOTH_MEETING_TITLE"] == "Invented \"planning\" second line")
        #expect(env["KLEOTH_MEETING_DATE"] == "2026-01-01")
        #expect(env["KLEOTH_MEETING_STARTED_AT"] == "2026-01-01T10:00:00Z")
        #expect(env["KLEOTH_SUMMARY_MD"] == dir + "/summary.md")
        #expect(env["KLEOTH_TRANSCRIPT_MD"] == dir + "/transcript.md")
        #expect(env["KLEOTH_META_JSON"] == dir + "/meta.json")
        #expect(env["KLEOTH_ATTEMPT"] == "2")
        #expect(env["KLEOTH_TEST"] == nil)
        #expect(env["PATH"] == "/Users/invented/.local/bin:" + AfterMeetingCommand.systemPath)
        #expect(env["HOME"] == "/Users/invented" && env["SSH_AUTH_SOCK"] == "/tmp/agent.sock")
        // No key, no settings, no loader tricks from Kleoth's own environment.
        #expect(env["OPENROUTER_API_KEY"] == nil && env["ELEVENLABS_API_KEY"] == nil && env["DYLD_INSERT_LIBRARIES"] == nil)
        let allowed = Set(AfterMeetingCommand.passedThrough + ["PATH"])
        #expect(env.keys.allSatisfy { $0.hasPrefix("KLEOTH_") || allowed.contains($0) })
        #expect(AfterMeetingCommand.environment(for: meeting, attempt: 1, isTest: true, inherited: inherited)["KLEOTH_TEST"] == "1")
    }

    @Test func exitCodesMapToDoneRetryAndFailed() {
        // A success keeps its status only, never what the program printed (review item 6).
        #expect(AfterMeetingCommand.outcome(status: 0, stdout: "sent\n", stderr: "") == .done("Exit 0"))
        #expect(AfterMeetingCommand.outcome(status: 0, stdout: "", stderr: "") == .done("Exit 0"))
        #expect(AfterMeetingCommand.outcome(status: 75, stdout: "", stderr: "host asleep\n") == .transient("Exit 75: host asleep"))
        #expect(AfterMeetingCommand.outcome(status: 1, stdout: "log\nlast out", stderr: "") == .permanent("Exit 1: last out"))
        // stderr's last line wins over stdout's.
        #expect(AfterMeetingCommand.outcome(status: 2, stdout: "out", stderr: "warn\nreal reason\n") == .permanent("Exit 2: real reason"))
        #expect(AfterMeetingCommand.outcome(status: 127, stdout: "", stderr: "") == .permanent("Exit 127"))
    }

    @Test func aPathThatCannotRunIsNamed() throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain.sh")
        try Data("#!/bin/sh\n".utf8).write(to: plain)
        #expect(AfterMeetingCommand.problem(with: nil)?.contains("No command is set") == true)
        #expect(AfterMeetingCommand.problem(with: dir.appendingPathComponent("missing"))?.contains("There is no file") == true)
        #expect(AfterMeetingCommand.problem(with: dir)?.contains("is a folder") == true)
        #expect(AfterMeetingCommand.problem(with: plain)?.contains("not executable") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: plain.path)
        #expect(AfterMeetingCommand.problem(with: plain) == nil)
    }

    @Test func runsDirectlyWithTheFolderAsTheOnlyArgument() async throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("hook")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let meeting = AfterMeetingFixture.meeting(directory: dir.appendingPathComponent("meeting-2026-01-01-100000 $(rm -rf ~)"))
        let runner = MockProcessRunner(stdout: "ok")
        let outcome = await AfterMeetingCommand.run(script.path, on: meeting, timeoutSeconds: 30, attempt: 1, isTest: false,
                                                    runner: runner, inherited: inherited)
        #expect(outcome == .done("Exit 0"))
        let call = try #require(runner.calls.first)
        #expect(call.executable == script)
        #expect(call.arguments == [meeting.directory.path])
        #expect(call.stdin == nil)
        #expect(call.timeout == 30)
        #expect(call.currentDirectory == meeting.directory)
    }

    @Test func aTimeoutIsTriedAgainAndALaunchFailureIsNot() async throws {
        let dir = try AfterMeetingFixture.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("hook")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let meeting = AfterMeetingFixture.meeting()
        let timedOut = await AfterMeetingCommand.run(script.path, on: meeting, timeoutSeconds: 7, attempt: 1, isTest: false,
                                                     runner: MockProcessRunner(results: [.failure(ProviderError.timedOut)]))
        #expect(timedOut == .transient("Timed out after 7 s and was stopped."))
        let refused = await AfterMeetingCommand.run(script.path, on: meeting, timeoutSeconds: 7, attempt: 1, isTest: false,
                                                    runner: MockProcessRunner(results: [.failure(CocoaError(.fileReadNoPermission))]))
        guard case .permanent(let line) = refused else { Issue.record("\(refused)"); return }
        #expect(line.hasPrefix("Couldn't start hook"))
        let unset = await AfterMeetingCommand.run("", on: meeting, timeoutSeconds: 7, attempt: 1, isTest: false,
                                                  runner: MockProcessRunner(stdout: ""))
        guard case .permanent = unset else { Issue.record("\(unset)"); return }
    }

    // The two tests against a real script live in AfterMeetingProcessTests (serialized).
}
