import Foundation

/// One `t3` call on the user's machine (live-check design §3.6). The message
/// itself never appears here: it always travels on stdin.
public enum T3Operation: Sendable, Equatable {
    /// `t3 thread start --title … [--provider … --model …] --wait --json <project> -`
    case start(project: String, title: String, provider: String?, model: String?)
    /// `t3 thread send --wait --json <thread> -`
    case send(thread: String)
    /// The Settings Test: finds `t3`, resolves the project (`thread list`,
    /// output discarded on the far side) and prints `ok`. Starts nothing.
    case check(project: String)
    /// `t3 thread list --json --project <project>`: finds a thread a timed-out
    /// start may have created (`T3Agent.findThread`).
    case list(project: String)
    /// After a meeting (design 2026-12-08 §5): `t3 thread send <thread> -`,
    /// no `--wait`: the message is queued and the agent works on its own time.
    case deliver(thread: String)
    /// After a meeting: `t3 thread start --title … [--provider … --model …]
    /// <project> -`, no `--wait`.
    case open(project: String, title: String, provider: String?, model: String?)
}

/// Builds the ssh command line. Pure and unit-tested: this is the only place
/// a remote command string is assembled, and nothing user- or model-supplied
/// reaches it except as a validated, single-quoted word (§3.6).
public enum LiveCheckRemote {
    /// The local client. Never the user's PATH: `/usr/bin/ssh` is the system's.
    public static let sshExecutable = URL(fileURLWithPath: "/usr/bin/ssh")

    /// Seconds ssh may take to open a connection.
    public static let connectTimeout = 10
    /// How long the shared connection outlives its last use.
    public static let controlPersistSeconds = 600

    /// Sets `t3` to the newest installed `t3` on the far side (0.1.11 is not
    /// on PATH). The seed gives the agent this same line for reading the
    /// project's other threads (`LiveCheckPrompt.instructions`, rule 4).
    static let resolveT3 = #"t3=$(ls -d ~/.t3/runtime/versions/*/t3 2>/dev/null | sort -V | tail -1)"#

    /// ``resolveT3``, or a plain error on stderr and exit 127. Then `exec "$t3"
    /// "$@"`. No single quote and no backslash may appear here: the whole
    /// script is one single-quoted word for the login shell, and fish treats
    /// `\'` and `\\` inside single quotes as escapes where bash does not.
    static let findT3 = resolveT3 + #"; if [ -z "$t3" ]; then echo "kleoth: no t3 found under ~/.t3/runtime/versions on this machine" >&2; exit 127; fi"#
    static let execScript = findT3 + #"; exec "$t3" "$@""#
    static let checkScript = findT3 + #"; "$t3" thread list --json --project "$1" >/dev/null || exit $?; echo ok"#

    /// The remote command string ssh hands to the far side's login shell:
    /// `bash -c '<fixed script>' _ '<arg>' …` — the login shell may be fish
    /// (the user's VM), so bash is asked for explicitly, and every argument is
    /// a positional parameter the script only ever expands quoted.
    public static func command(for operation: T3Operation) throws -> String {
        let script: String
        var arguments: [String]
        switch operation {
        case let .start(project, title, provider, model):
            script = execScript
            arguments = ["thread", "start", "--title", LiveCheckValidation.title(title)]
            if let provider, let model, !provider.isEmpty, !model.isEmpty {
                arguments += [
                    "--provider", try LiveCheckValidation.slug(provider, field: "provider"),
                    "--model", try LiveCheckValidation.slug(model, field: "model"),
                ]
            }
            arguments += ["--wait", "--json", try LiveCheckValidation.project(project), "-"]
        case let .send(thread):
            script = execScript
            arguments = ["thread", "send", "--wait", "--json", try LiveCheckValidation.threadId(thread), "-"]
        case let .check(project):
            script = checkScript
            arguments = [try LiveCheckValidation.project(project)]
        case let .list(project):
            script = execScript
            arguments = ["thread", "list", "--json", "--project", try LiveCheckValidation.project(project)]
        case let .deliver(thread):
            script = execScript
            arguments = ["thread", "send", try LiveCheckValidation.threadId(thread), "-"]
        case let .open(project, title, provider, model):
            script = execScript
            arguments = ["thread", "start", "--title", LiveCheckValidation.title(title)]
            if let provider, let model, !provider.isEmpty, !model.isEmpty {
                arguments += [
                    "--provider", try LiveCheckValidation.slug(provider, field: "provider"),
                    "--model", try LiveCheckValidation.slug(model, field: "model"),
                ]
            }
            arguments += [try LiveCheckValidation.project(project), "-"]
        }
        return try (["bash", "-c", quote(script), "_"] + arguments.map(quote)).joined(separator: " ")
    }

    /// The argv for `/usr/bin/ssh`: batch mode (never a password prompt), a
    /// connect timeout, no forwarding of any kind, connection reuse through
    /// `controlPath` when given, the user's extra options, then `--`, the host
    /// and the remote command. ssh keeps the FIRST value it gets for an
    /// option, so Kleoth's own come before the user's and before
    /// `~/.ssh/config`: a `LocalForward`, `RemoteForward`, `DynamicForward` or
    /// `ForwardAgent` set for the host there never rides along.
    public static func sshArguments(
        host: String,
        extraOptions: [String],
        controlPath: String?,
        remoteCommand: String
    ) throws -> [String] {
        var arguments = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeout)",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR",
            "-o", "ClearAllForwardings=yes",
            "-o", "ForwardAgent=no",
        ]
        if let controlPath {
            arguments += [
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(controlPath)",
                "-o", "ControlPersist=\(controlPersistSeconds)",
            ]
        }
        arguments += extraOptions
        arguments += ["--", try LiveCheckValidation.host(host), remoteCommand]
        return arguments
    }

    /// The argv for the connection warm-up run alongside the transcription:
    /// `true` on the far side, which opens (or checks) the shared connection.
    public static func warmArguments(host: String, extraOptions: [String], controlPath: String) throws -> [String] {
        try sshArguments(host: host, extraOptions: extraOptions, controlPath: controlPath, remoteCommand: "true")
    }

    /// One single-quoted shell word. Refuses a quote, a backslash or a
    /// control character rather than escaping it: no escaping rule is the same
    /// in fish, bash and zsh, and the validators keep all three out anyway.
    public static func quote(_ word: String) throws -> String {
        if word.unicodeScalars.contains(where: { $0 == "'" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) }) {
            throw LiveCheckValidation.Invalid(field: "remote argument", reason: "holds a quote, a backslash or a control character.")
        }
        return "'" + word + "'"
    }

    /// A unix socket path holds at most 103 bytes (`sun_path` is 104 with
    /// its NUL; a 104-byte bind fails "AF_UNIX path too long", probed
    /// 2026-12-03).
    static let socketPathLimit = 103
    /// `/%C`: the separator and 40 hex characters (a SHA-1 of the local
    /// host, remote host, port and user).
    static let controlNameLength = 41
    /// An OpenSSH master first binds `<ControlPath>.<16 random characters>`
    /// and renames it into place, so the socket path needs this much more room
    /// (`unix_listener: path "…" too long for Unix domain socket`, exit 255).
    static let masterSuffixLength = 17
    /// The longest control directory that fits: 45 bytes.
    static var maximumControlDirectoryLength: Int { socketPathLimit - controlNameLength - masterSuffixLength }

    /// Where the shared connection's socket lives: `%C` inside a private
    /// directory, the first of `preferred` and `fallback` whose path leaves
    /// room for the master's temporary name. `~/Library/Caches/dev.kleoth.app/ssh`
    /// fits only a home folder of `/Users/` plus at most 4 characters, so
    /// most Macs use the per-user `/tmp/kleoth-ssh-<uid>`. The directory must
    /// exist with mode 0700 (``controlDirectory(home:temporary:uid:)``); nil
    /// when neither fits.
    public static func controlPath(preferred: URL, fallback: URL) -> URL? {
        for directory in [preferred, fallback] {
            let path = directory.path
            if path.utf8.count <= maximumControlDirectoryLength,
               !path.contains(where: { $0.isWhitespace || $0 == "%" || $0 == "\"" }) {
                return directory
            }
        }
        return nil
    }

    /// The control directory, made private: `~/Library/Caches/dev.kleoth.app/ssh`,
    /// or `/tmp/kleoth-ssh-<uid>` when the home path is too long for a socket
    /// (``controlPath(preferred:fallback:)``).
    /// Created with mode 0700; an existing one must be a real directory owned
    /// by this user (its mode is then set to 0700). nil = no connection
    /// sharing (every press pays the full handshake, nothing else changes).
    public static func controlDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        temporary: URL = URL(fileURLWithPath: "/tmp", isDirectory: true),
        uid: uid_t = getuid()
    ) -> URL? {
        let preferred = home.appendingPathComponent("Library/Caches/dev.kleoth.app/ssh", isDirectory: true)
        let fallback = temporary.appendingPathComponent("kleoth-ssh-\(uid)", isDirectory: true)
        for candidate in [preferred, fallback] {
            guard controlPath(preferred: candidate, fallback: candidate) != nil,
                  makePrivate(candidate, uid: uid) else { continue }
            return candidate
        }
        return nil
    }

    static func makePrivate(_ directory: URL, uid: uid_t) -> Bool {
        let path = directory.path
        let manager = FileManager.default
        if (try? manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) == nil {
            return false
        }
        var info = stat()
        // lstat: a symlink planted at the path is refused, not followed.
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == uid else { return false }
        if info.st_mode & 0o777 != 0o700 {
            guard chmod(path, 0o700) == 0 else { return false }
        }
        return true
    }
}
