import Foundation

/// Action A — run a user-chosen program with the meeting folder (design §5).
/// Executed directly, never through a shell; the meeting reaches it only as
/// argument 1 (the folder's path) and the documented variables.
public enum AfterMeetingCommand {
    /// `EX_TEMPFAIL` (sysexits.h): "try again later".
    public static let retryExitCode: Int32 = 75

    /// The `PATH` every run gets, after `$HOME/.local/bin`: Homebrew on both
    /// architectures, then the system's. A GUI app's own PATH is only the
    /// system part, so `jq`, `gh` or `rsync` from Homebrew would be missing.
    public static let systemPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Inherited as they are when set; nothing else of Kleoth's environment is
    /// passed (no API keys a CLI run may hold, no settings).
    public static let passedThrough = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SSH_AUTH_SOCK"]

    /// The environment for `meeting` (design §5's table). `inherited` is the
    /// running process's environment; only ``passedThrough`` is taken from it.
    public static func environment(
        for meeting: AfterMeetingMeeting, attempt: Int, isTest: Bool, inherited: [String: String]
    ) -> [String: String] {
        var env: [String: String] = [:]
        for key in passedThrough {
            if let value = inherited[key], !value.isEmpty { env[key] = clean(value) }
        }
        let home = env["HOME"] ?? NSHomeDirectory()
        env["PATH"] = "\(home)/.local/bin:\(systemPath)"
        let dir = meeting.directory.standardizedFileURL
        func file(_ name: String) -> String { dir.appendingPathComponent(name).path }
        env["KLEOTH_EVENT"] = "summary.ready"
        env["KLEOTH_MEETING_DIR"] = dir.path
        env["KLEOTH_MEETING_ID"] = clean(meeting.id)
        env["KLEOTH_MEETING_TITLE"] = AfterMeetingText.line(meeting.title, limit: 500)
        env["KLEOTH_MEETING_DATE"] = clean(meeting.date)
        env["KLEOTH_MEETING_STARTED_AT"] = clean(meeting.startedAtText ?? "")
        env["KLEOTH_SUMMARY_MD"] = file("summary.md")
        env["KLEOTH_SUMMARY_JSON"] = file("summary.json")
        env["KLEOTH_TRANSCRIPT_MD"] = file("transcript.md")
        env["KLEOTH_TRANSCRIPT_JSON"] = file("transcript.json")
        env["KLEOTH_META_JSON"] = file("meta.json")
        env["KLEOTH_ATTEMPT"] = String(attempt)
        if isTest { env["KLEOTH_TEST"] = "1" }
        return env
    }

    /// The most output kept per stream while a command runs: its tail
    /// (review item 4; only the last line is ever kept after it).
    public static let outputLimit = 64 * 1024

    /// The commands running now, for the app to stop when it quits.
    public static let running = ProcessGroupRegistry()

    /// The runner commands go through: bounded output, listed in ``running``.
    public static var runner: FoundationProcessRunner {
        FoundationProcessRunner(outputLimit: outputLimit, registry: running)
    }

    /// The program `path` names: `~` expanded, then it must be absolute
    /// (review item 8: a relative path is never resolved against whatever
    /// folder the app or the CLI happens to run in). Nil when it is not.
    public static func executableURL(path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded)
    }

    /// Why the command at `path` (as typed) cannot be run; nil when it can.
    public static func problem(path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "No command is set: choose one in Settings → After a Meeting." }
        guard let url = executableURL(path: trimmed) else { return "The command must be a full path (\(trimmed))." }
        return problem(with: url)
    }

    /// Why `url` cannot be run, in the words the page shows; nil when it is an
    /// absolute path to an executable regular file (a link to one is fine).
    public static func problem(with url: URL?) -> String? {
        guard let url else { return "No command is set: choose one in Settings → After a Meeting." }
        let path = url.path
        guard path.hasPrefix("/") else { return "The command must be a full path (\(path))." }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return "There is no file at \(path)."
        }
        guard !isDirectory.boolValue else { return "\(path) is a folder, not a program." }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return "\(path) is not executable (chmod +x it)."
        }
        return nil
    }

    /// What a finished run means (design §5): 0 done, 75 later, else failed.
    /// A success keeps only its status; a failure keeps its last output line,
    /// scrubbed and short (review item 6): never what the program printed.
    public static func outcome(status: Int32, stdout: String, stderr: String) -> AfterMeetingOutcome {
        switch status {
        case 0:
            return .done("Exit 0")
        case retryExitCode:
            return .transient(errorLine(status: status, stdout: stdout, stderr: stderr))
        default:
            return .permanent(errorLine(status: status, stdout: stdout, stderr: stderr))
        }
    }

    /// `Exit N: <last line of stderr, else stdout>`, scrubbed and bounded.
    static func errorLine(status: Int32, stdout: String, stderr: String) -> String {
        let tail = AfterMeetingText.scrubbedLastLine(of: stderr) ?? AfterMeetingText.scrubbedLastLine(of: stdout)
        return AfterMeetingText.line(tail.map { "Exit \(status): \($0)" } ?? "Exit \(status)")
    }

    /// Runs the command at `path` (as typed in Settings) once on `meeting`
    /// and says what came of it. Never throws: a launch failure is
    /// permanent, a timeout transient, a run stopped by the app's quit
    /// transient (the round waits for the next launch).
    public static func run(
        _ path: String, on meeting: AfterMeetingMeeting, timeoutSeconds: Int, attempt: Int, isTest: Bool,
        runner: any ProcessRunner, inherited: [String: String] = ProcessInfo.processInfo.environment
    ) async -> AfterMeetingOutcome {
        if let problem = problem(path: path) { return .permanent(problem) }
        guard let url = executableURL(path: path) else { return .permanent("No command is set.") }
        let env = environment(for: meeting, attempt: attempt, isTest: isTest, inherited: inherited)
        do {
            let result = try await runner.run(
                executable: url, arguments: [meeting.directory.standardizedFileURL.path], stdin: nil,
                environment: env, timeout: TimeInterval(timeoutSeconds), currentDirectory: meeting.directory)
            return outcome(status: result.status, stdout: result.stdoutText, stderr: result.stderrText)
        } catch ProviderError.timedOut {
            return .transient("Timed out after \(timeoutSeconds) s and was stopped.")
        } catch is CancellationError {
            return .transient("Stopped before it finished (Kleoth quit or the run was cancelled).")
        } catch {
            return .permanent("Couldn't start \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// An environment value: no NUL or other control characters but tab.
    private static func clean(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter {
            $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
        }))
    }
}
