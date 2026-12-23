import Foundation

/// The seam under ``T3Agent``: run one `t3` operation on the user's machine
/// with `message` on stdin. ``SSHT3Remote`` in the app and the probe; a fake
/// in tests. A non-zero exit is NOT an error here (the agent reads it);
/// throws `ProviderError.timedOut` past `timeout` and `CancellationError` when
/// the calling task is cancelled — in both cases the process is killed.
public protocol T3Remote: Sendable {
    func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult
    /// Opens (or checks) the shared connection, best effort: run alongside
    /// the transcription so a cold press does not pay the handshake later.
    func warm(timeout: TimeInterval) async
}

/// `/usr/bin/ssh` through a ``ProcessRunner``.
public struct SSHT3Remote: T3Remote {
    public let host: String
    public let extraOptions: [String]
    /// The private directory holding the shared connection's socket; nil = no reuse.
    public let controlDirectory: URL?
    public let runner: any ProcessRunner

    public init(host: String, extraOptions: [String], controlDirectory: URL?, runner: any ProcessRunner) {
        self.host = host
        self.extraOptions = extraOptions
        self.controlDirectory = controlDirectory
        self.runner = runner
    }

    /// From the stored settings (validates host and options).
    public init(settings: LiveCheckSettings, controlDirectory: URL?, runner: any ProcessRunner) throws {
        self.init(
            host: try LiveCheckValidation.host(settings.host),
            extraOptions: try LiveCheckValidation.sshOptions(settings.sshOptions),
            controlDirectory: controlDirectory,
            runner: runner
        )
    }

    var controlPath: String? { controlDirectory.map { $0.path + "/%C" } }

    public func arguments(for operation: T3Operation) throws -> [String] {
        try LiveCheckRemote.sshArguments(
            host: host, extraOptions: extraOptions, controlPath: controlPath,
            remoteCommand: LiveCheckRemote.command(for: operation)
        )
    }

    public func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult {
        try await runner.run(
            executable: LiveCheckRemote.sshExecutable,
            arguments: arguments(for: operation),
            stdin: message.map { Data($0.utf8) },
            environment: Self.environment(),
            timeout: timeout
        )
    }

    public func warm(timeout: TimeInterval) async {
        guard let controlPath,
              let arguments = try? LiveCheckRemote.warmArguments(host: host, extraOptions: extraOptions, controlPath: controlPath)
        else { return }
        _ = try? await runner.run(
            executable: LiveCheckRemote.sshExecutable, arguments: arguments, stdin: nil,
            environment: Self.environment(), timeout: timeout
        )
    }

    /// What ssh needs from Kleoth's environment and nothing else: the home
    /// folder (its config and keys), the agent socket, the locale, and a PATH
    /// that also finds the Homebrew tools a `ProxyCommand` or `Match exec` in
    /// `~/.ssh/config` names (`cloudflared`, `tailscale`, …) — the app's own
    /// PATH is launchd's, without them. System folders first.
    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "SSH_AUTH_SOCK", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR"] {
            if let value = base[key] { out[key] = value }
        }
        out["PATH"] = childPath
        return out
    }

    static let childPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
}

/// What `t3 thread start|send --wait --json` prints (probed on 0.1.11,
/// 2026-12-03): `{"threadId":"mcp:<uuid>","runId":"run:thread:…:ordinal:N",
/// "status":"completed","reply":"…","error":null}`. Decoded leniently: an
/// `error` that is an object is kept as its text. `threadId` is as printed:
/// ``T3Agent`` validates it before anything keeps it.
public struct T3WaitReply: Sendable, Equatable {
    public var threadId: String?
    public var runId: String?
    public var status: String?
    public var reply: String?
    public var error: String?

    public init(threadId: String? = nil, runId: String? = nil, status: String? = nil, reply: String? = nil, error: String? = nil) {
        self.threadId = threadId
        self.runId = runId
        self.status = status
        self.reply = reply
        self.error = error
    }

    /// The reply object in `data`, wherever it sits: t3 (or Node under it)
    /// may print warnings before it — even a JSON log line — and more lines
    /// after it. Every `{` that opens a line starts a candidate, cut at its
    /// matching `}` (strings and escapes respected) and parsed; the last
    /// object holding `threadId`, `runId` or `status` wins, else the last
    /// holding `reply` or `error`. nil when there is none (t3 printed
    /// nothing, or text).
    public static func parse(_ data: Data) -> T3WaitReply? {
        let text = String(decoding: data, as: UTF8.self)
        var strong: [String: Any]?
        var weak: [String: Any]?
        for start in lineOpeningBraces(text) {
            guard let end = matchingBrace(text, from: start),
                  let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
            else { continue }
            if ["threadId", "runId", "status"].contains(where: { object[$0] != nil }) {
                strong = object
            } else if ["reply", "error"].contains(where: { object[$0] != nil }) {
                weak = object
            }
        }
        guard let object = strong ?? weak else { return nil }
        func string(_ key: String) -> String? {
            switch object[key] {
            case let value as String: return value
            case let value as [String: Any]:
                return (value["message"] as? String) ?? (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
                    .map { String(decoding: $0, as: UTF8.self) }
            case let value as NSNumber: return value.stringValue
            default: return nil
            }
        }
        return T3WaitReply(
            threadId: string("threadId"), runId: string("runId"), status: string("status"),
            reply: string("reply"), error: string("error")
        )
    }

    /// Each `{` that is the first non-blank character of a line.
    static func lineOpeningBraces(_ text: String) -> [String.Index] {
        var starts: [String.Index] = []
        var atLineStart = true
        var index = text.utf8.startIndex
        while index < text.utf8.endIndex {
            let byte = text.utf8[index]
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                atLineStart = true
            } else if atLineStart, byte == UInt8(ascii: "{") {
                starts.append(index)
                atLineStart = false
            } else if byte != UInt8(ascii: " "), byte != UInt8(ascii: "\t") {
                atLineStart = false
            }
            index = text.utf8.index(after: index)
        }
        return starts
    }

    /// The `}` that closes the object opening at `start`, skipping braces
    /// inside strings; nil when it never closes.
    static func matchingBrace(_ text: String, from start: String.Index) -> String.Index? {
        let bytes = text.utf8
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < bytes.endIndex {
            let byte = bytes[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") {
                depth += 1
            } else if byte == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return index }
            }
            index = bytes.index(after: index)
        }
        return nil
    }
}

/// Why a press got no answer from T3, in the card's words.
public enum T3Failure: Error, Equatable, Sendable, CustomStringConvertible {
    /// ssh could not connect or authenticate (exit 255).
    case unreachable(host: String, detail: String)
    /// No `t3` on the far side (exit 127 from the remote script).
    case notInstalled(host: String)
    /// t3 refused (exit 1 without a run): a wrong project or thread id, a message too long.
    case refused(detail: String)
    /// The agent's run failed (exit 1 with a run, or a status other than completed).
    case runFailed(detail: String)
    /// Exit 2: the agent stopped to ask the user something (an approval, a question).
    case waitingForAnswer(reply: String?)
    /// t3 printed something Kleoth could not read.
    case unreadable(detail: String)
    /// The request's deadline passed; the process was killed.
    case timedOut(seconds: Int)

    public var description: String {
        switch self {
        case let .unreachable(host, detail):
            return "Couldn't reach \(host) over SSH" + (detail.isEmpty ? "." : ": \(detail)")
        case let .notInstalled(host):
            return "t3 isn't installed on \(host) (looked under ~/.t3/runtime/versions)."
        case let .refused(detail):
            if detail.contains("no default model") {
                // t3: "Pass modelSelection: the project has no default model. …"
                return "This T3 project has no default model: set the T3 provider and model with Edit… at your agent, in Settings → Meetings or Automations."
            }
            return detail.isEmpty ? "t3 refused the request." : detail
        case let .runFailed(detail):
            return detail.isEmpty ? "The agent's run failed." : "The agent's run failed: \(detail)"
        case let .waitingForAnswer(reply):
            let asked = reply.map(Self.firstLine).flatMap { $0.isEmpty ? nil : $0 }
            return (asked.map { "The agent asks you in T3 Code: “\($0)”" } ?? "The agent asked you something in T3 Code.")
                + " Answer it there. Kleoth sends nothing more to that thread: your next press starts a new one."
        case let .unreadable(detail):
            return "Kleoth couldn't read t3's answer" + (detail.isEmpty ? "." : ": \(detail)")
        case let .timedOut(seconds):
            return "No answer within \(seconds) s."
        }
    }

    /// Whether Retry can resend the same message (the thread may have it
    /// already for a run failure, which is the agent's to explain). Never
    /// for an agent waiting on the user: a resend would land as the answer
    /// to its question.
    public var isRetryable: Bool {
        switch self {
        case .notInstalled, .waitingForAnswer: return false
        default: return true
        }
    }

    /// The first non-empty line, at most 140 characters.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 140 ? String(line.prefix(139)) + "…" : line
    }
}

/// A reply, and what it took.
public struct T3Answer: Sendable, Equatable {
    public var threadId: String
    public var reply: String
    public var seconds: TimeInterval
    public var exitStatus: Int32
}

/// Starts or continues the meeting's thread and waits for the reply (design
/// §3.5): `thread start --wait --json` on the first press, `thread send
/// --wait --json` after. No polling — t3 waits.
public struct T3Agent: Sendable {
    public let remote: any T3Remote
    public let host: String

    public init(remote: any T3Remote, host: String) {
        self.remote = remote
        self.host = host
    }

    /// The thread a failure left behind, if t3 printed one: a `start` whose
    /// run failed still made its thread, and the retry must `send` to it.
    public struct Failure: Error, Sendable {
        public let reason: T3Failure
        public let threadId: String?
        public let exitStatus: Int32?
        public let seconds: TimeInterval
    }

    /// Sends `message` and waits. `thread` nil = start a new thread with
    /// `start` (project, title, provider, model).
    ///
    /// - Throws: ``Failure``; `CancellationError` when cancelled (the ssh
    ///   process is killed by the runner either way).
    public func ask(
        message: String,
        thread: String?,
        start: (project: String, title: String, provider: String?, model: String?),
        timeout: TimeInterval
    ) async throws -> T3Answer {
        // T3 counts a JavaScript string's length: UTF-16 units.
        if message.utf16.count > LiveCheckPrompt.t3MessageLimit {
            throw Failure(reason: .refused(detail: "The message is longer than T3's limit of 120,000 characters."), threadId: thread, exitStatus: nil, seconds: 0)
        }
        let operation: T3Operation = thread.map { .send(thread: $0) }
            ?? .start(project: start.project, title: start.title, provider: start.provider, model: start.model)
        let started = ContinuousClock.now
        let result: ProcessResult
        do {
            result = try await remote.run(operation, message: message, timeout: timeout)
        } catch let error as ProviderError where error == .timedOut {
            throw Failure(reason: .timedOut(seconds: Int(timeout.rounded())), threadId: thread, exitStatus: nil, seconds: Self.seconds(since: started))
        } catch let error as LiveCheckValidation.Invalid {
            throw Failure(reason: .refused(detail: error.description), threadId: thread, exitStatus: nil, seconds: 0)
        }
        try Task.checkCancellation()
        let seconds = Self.seconds(since: started)
        switch Self.interpret(result, host: host) {
        case let .success(reply):
            // A send stays on its thread; a start's id is the one printed,
            // and only a valid one is ever kept (it goes back into a command line).
            guard let threadId = thread ?? reply.threadId else {
                throw Failure(reason: .unreadable(detail: "no thread id in the reply"), threadId: nil, exitStatus: result.status, seconds: seconds)
            }
            return T3Answer(threadId: threadId, reply: reply.reply ?? "", seconds: seconds, exitStatus: result.status)
        case let .failure(failure):
            throw Failure(reason: failure.reason, threadId: thread ?? failure.threadId, exitStatus: result.status, seconds: seconds)
        }
    }

    /// The Settings Test: ssh, `t3` and the project, nothing started.
    /// Returns the round trip's seconds.
    public func check(project: String, timeout: TimeInterval) async throws -> TimeInterval {
        let started = ContinuousClock.now
        let result: ProcessResult
        do {
            result = try await remote.run(.check(project: project), message: nil, timeout: timeout)
        } catch let error as ProviderError where error == .timedOut {
            throw T3Failure.timedOut(seconds: Int(timeout.rounded()))
        } catch let error as LiveCheckValidation.Invalid {
            throw T3Failure.refused(detail: error.description)
        }
        let seconds = Self.seconds(since: started)
        if result.status == 0, result.stdoutText.contains("ok") { return seconds }
        if case let .failure(failure) = Self.interpret(result, host: host) { throw failure.reason }
        throw T3Failure.unreadable(detail: Self.firstLine(result.stdoutText))
    }

    /// The newest thread in `project` titled exactly `title`, created at or
    /// after `earliest`, and not one of `excluding`: what a `start` that was
    /// killed (the deadline, a close) may have made before it printed its id.
    /// A thread without a readable `createdAt` never matches. nil when none
    /// (or the list can't be read) — the caller then starts a new thread,
    /// never sends this meeting's speech into an older one.
    public func findThread(
        project: String, title: String, createdAtOrAfter earliest: Date,
        excluding known: Set<String> = [], timeout: TimeInterval
    ) async -> String? {
        guard let result = try? await remote.run(.list(project: project), message: nil, timeout: timeout),
              result.status == 0,
              let array = try? JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]]
        else { return nil }
        let wanted = LiveCheckValidation.title(title)
        // `thread list` is not in creation order (probed 2026-12-03): the
        // newest by `createdAt` wins.
        let matches = array.compactMap { thread -> (id: String, created: Date)? in
            guard (thread["title"] as? String) == wanted,
                  let id = thread["threadId"] as? String ?? thread["id"] as? String,
                  (try? LiveCheckValidation.threadId(id)) != nil, !known.contains(id),
                  let created = (thread["createdAt"] as? String).flatMap(Self.date), created >= earliest
            else { return nil }
            return (id, created)
        }
        return matches.max { $0.created < $1.created }?.id
    }

    /// ISO 8601, with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    // MARK: - Exit codes

    struct Interpreted: Error {
        let reason: T3Failure
        let threadId: String?
    }

    /// 0 = a reply (unless its status says otherwise), 1 = a failed run or a
    /// refusal, 2 = the agent waits for the user, 127 = no t3, 255 = ssh.
    static func interpret(_ result: ProcessResult, host: String) -> Result<T3WaitReply, Interpreted> {
        let reply = T3WaitReply.parse(result.stdout)
        let stderr = firstLine(result.stderrText)
        // A thread id goes back into a later command line: one that fails
        // validation makes the whole reply unreadable, and is never kept.
        if let id = reply?.threadId, (try? LiveCheckValidation.threadId(id)) == nil {
            return .failure(Interpreted(reason: .unreadable(detail: "t3 printed a thread id Kleoth can't use"), threadId: nil))
        }
        switch result.status {
        case 0:
            guard let reply else {
                return .failure(Interpreted(reason: .unreadable(detail: firstLine(result.stdoutText)), threadId: nil))
            }
            if let status = reply.status, status != "completed" {
                let detail = reply.error ?? "status \(status)"
                return .failure(Interpreted(reason: .runFailed(detail: detail), threadId: reply.threadId))
            }
            return .success(reply)
        case 2:
            return .failure(Interpreted(reason: .waitingForAnswer(reply: reply?.reply), threadId: reply?.threadId))
        case 127:
            return .failure(Interpreted(reason: .notInstalled(host: host), threadId: nil))
        case 255:
            return .failure(Interpreted(reason: .unreachable(host: host, detail: stderr), threadId: nil))
        default:
            if let reply, reply.threadId != nil || reply.runId != nil {
                return .failure(Interpreted(reason: .runFailed(detail: reply.error ?? stderr), threadId: reply.threadId))
            }
            let detail = stderr.isEmpty ? "t3 exited with status \(result.status)." : stderr
            return .failure(Interpreted(reason: .refused(detail: detail), threadId: nil))
        }
    }

    /// The first non-empty line, at most 300 characters.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 300 ? String(line.prefix(300)) + "…" : line
    }

    static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}
