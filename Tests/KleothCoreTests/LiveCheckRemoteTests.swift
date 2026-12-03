import Testing
import Foundation
@testable import KleothCore

/// The ssh command line (live-check design §3.6): one pure builder, every
/// value a validated single-quoted word, the message only ever on stdin.
/// The shell round trips run the built command through real login shells
/// (zsh, bash, and fish when installed — the user's VM runs fish) against a
/// fake `t3` that prints its argv.
@Suite struct LiveCheckRemoteTests {
    private let project = "11111111-2222-3333-4444-555555555555"

    @Test func controlDirectoryIsPrivateAndRefusesAPlantedLink() throws {
        // Short on purpose: a socket path must fit 104 bytes.
        let root = URL(fileURLWithPath: "/tmp/kl-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let temporary = root.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let made = try #require(LiveCheckRemote.controlDirectory(home: home, temporary: temporary))
        #expect(made.path.hasSuffix("Library/Caches/dev.kleoth.app/ssh"))
        var info = stat()
        #expect(lstat(made.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o700)
        // A loosened one is tightened again.
        chmod(made.path, 0o755)
        #expect(LiveCheckRemote.controlDirectory(home: home, temporary: temporary) == made)
        #expect(lstat(made.path, &info) == 0 && info.st_mode & 0o777 == 0o700)

        // A home too long for a socket path falls back; a symlink there is refused.
        let longHome = root.appendingPathComponent(String(repeating: "h", count: 80))
        let fallback = temporary.appendingPathComponent("kleoth-ssh-\(getuid())")
        try FileManager.default.createSymbolicLink(at: fallback, withDestinationURL: root)
        #expect(LiveCheckRemote.controlDirectory(home: longHome, temporary: temporary) == nil)
        try FileManager.default.removeItem(at: fallback)
        #expect(LiveCheckRemote.controlDirectory(home: longHome, temporary: temporary)?.lastPathComponent == "kleoth-ssh-\(getuid())")
    }

    @Test func sendCommandIsExact() throws {
        let command = try LiveCheckRemote.command(for: .send(thread: "mcp:abc-123"))
        #expect(command == "bash -c '\(LiveCheckRemote.execScript)' _ 'thread' 'send' '--wait' '--json' 'mcp:abc-123' '-'")
        #expect(!LiveCheckRemote.execScript.contains("'"))
        #expect(!LiveCheckRemote.execScript.contains("\\"))
        #expect(!LiveCheckRemote.checkScript.contains("'"))
        #expect(!LiveCheckRemote.checkScript.contains("\\"))
    }

    @Test func startCommandCarriesTitleAndOptionalModel() throws {
        let bare = try LiveCheckRemote.command(for: .start(project: project, title: "Kleoth: Sync", provider: nil, model: nil))
        #expect(bare.hasSuffix("_ 'thread' 'start' '--title' 'Kleoth: Sync' '--wait' '--json' '\(project)' '-'"))
        let pinned = try LiveCheckRemote.command(for: .start(project: project, title: "T", provider: "prov_1", model: "model-2"))
        #expect(pinned.contains("'--provider' 'prov_1' '--model' 'model-2' '--wait'"))
        // One of the two alone is never sent.
        let half = try LiveCheckRemote.command(for: .start(project: project, title: "T", provider: "prov_1", model: nil))
        #expect(!half.contains("--provider"))
    }

    @Test func hostileValuesNeverReachTheCommand() {
        #expect(throws: LiveCheckValidation.Invalid.self) {
            try LiveCheckRemote.command(for: .send(thread: "x'; rm -rf ~; echo '"))
        }
        #expect(throws: LiveCheckValidation.Invalid.self) {
            try LiveCheckRemote.command(for: .start(project: "p$(id)", title: "t", provider: nil, model: nil))
        }
        #expect(throws: LiveCheckValidation.Invalid.self) {
            try LiveCheckRemote.command(for: .start(project: "p", title: "t", provider: "a b", model: "m"))
        }
        #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckRemote.quote("it's") }
        #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckRemote.quote("a\\b") }
        #expect(throws: LiveCheckValidation.Invalid.self) { try LiveCheckRemote.quote("a\nb") }
    }

    @Test func sshArgumentsPutOptionsBeforeTheHostAndReuseTheConnection() throws {
        let arguments = try LiveCheckRemote.sshArguments(
            host: "devbox", extraOptions: ["-i", "~/.ssh/id_example"],
            controlPath: "/tmp/kleoth-ssh-501/%C", remoteCommand: "true"
        )
        #expect(arguments.prefix(3) == ["-T", "-o", "BatchMode=yes"])
        #expect(arguments.contains("ConnectTimeout=10"))
        #expect(arguments.contains("ControlMaster=auto"))
        #expect(arguments.contains("ControlPath=/tmp/kleoth-ssh-501/%C"))
        #expect(arguments.contains("ControlPersist=600"))
        #expect(Array(arguments.suffix(5)) == ["-i", "~/.ssh/id_example", "--", "devbox", "true"])
        let plain = try LiveCheckRemote.sshArguments(host: "devbox", extraOptions: [], controlPath: nil, remoteCommand: "true")
        #expect(!plain.contains("ControlMaster=auto"))
        #expect(throws: LiveCheckValidation.Invalid.self) {
            try LiveCheckRemote.sshArguments(host: "-oProxyCommand=x", extraOptions: [], controlPath: nil, remoteCommand: "true")
        }
    }

    @Test func controlPathFitsTheSocketLimit() {
        let short = URL(fileURLWithPath: "/Users/me/Library/Caches/dev.kleoth/ssh")
        let fallback = URL(fileURLWithPath: "/tmp/kleoth-ssh-501")
        #expect(LiveCheckRemote.controlPath(preferred: short, fallback: fallback) == short)
        let long = URL(fileURLWithPath: "/Users/" + String(repeating: "x", count: 70) + "/Library/Caches/dev.kleoth/ssh")
        #expect(LiveCheckRemote.controlPath(preferred: long, fallback: fallback) == fallback)
        let spaced = URL(fileURLWithPath: "/Users/my name/Library/Caches/dev.kleoth/ssh")
        #expect(LiveCheckRemote.controlPath(preferred: spaced, fallback: fallback) == fallback)
    }

    // MARK: - Real shells

    /// A HOME with two fake t3 versions; the newer prints its argv one per
    /// line in brackets, then stdin.
    private func fakeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-t3-home-\(UUID().uuidString)")
        for version in ["0.1.9", "0.1.11"] {
            let dir = home.appendingPathComponent(".t3/runtime/versions/\(version)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let script = dir.appendingPathComponent("t3")
            let body = version == "0.1.11"
                ? "#!/bin/sh\nfor a in \"$@\"; do printf '[%s]\\n' \"$a\"; done\ncat\n"
                : "#!/bin/sh\necho old version\n"
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        return home
    }

    private func run(shell: String, command: String, home: URL, stdin: String) async throws -> ProcessResult {
        try await FoundationProcessRunner().run(
            executable: URL(fileURLWithPath: shell), arguments: ["-c", command], stdin: Data(stdin.utf8),
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"], timeout: 20
        )
    }

    private var loginShells: [String] {
        ["/bin/zsh", "/bin/bash", "/bin/sh", "/usr/local/bin/fish", "/opt/homebrew/bin/fish"]
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Test func everyLoginShellHandsT3TheExactArguments() async throws {
        let home = try fakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Everything the cleaner lets through that a shell would love to eat.
        let title = LiveCheckValidation.title("Kleoth: $(touch pwned) ; `id` | & * ? ~ ! %s {a,b} >x 'q' \"d\" \\")
        let command = try LiveCheckRemote.command(for: .start(project: project, title: title, provider: "prov_1", model: "model-2"))
        let message = "line one\n$(not run) `nor this` 'quoted'\n"
        for shell in loginShells {
            let result = try await run(shell: shell, command: command, home: home, stdin: message)
            #expect(result.status == 0, "\(shell): \(result.stderrText)")
            let expected = ["thread", "start", "--title", title, "--provider", "prov_1", "--model", "model-2", "--wait", "--json", project, "-"]
                .map { "[\($0)]" }.joined(separator: "\n") + "\n" + message
            #expect(result.stdoutText == expected, "\(shell)")
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("pwned").path))
            #expect(!FileManager.default.fileExists(atPath: "pwned"))
        }
    }

    @Test func checkScriptPrintsOkAndMissingT3IsExit127() async throws {
        let home = try fakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let check = try LiveCheckRemote.command(for: .check(project: project))
        let ok = try await run(shell: "/bin/zsh", command: check, home: home, stdin: "")
        #expect(ok.stdoutText == "ok\n")

        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-t3-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let missing = try await run(shell: "/bin/zsh", command: try LiveCheckRemote.command(for: .send(thread: "mcp:x")), home: empty, stdin: "")
        #expect(missing.status == 127)
        #expect(missing.stderrText.contains("no t3 found"))
    }
}
