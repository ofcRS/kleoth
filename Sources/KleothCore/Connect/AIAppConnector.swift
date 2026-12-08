import Foundation

/// The AI apps Kleoth connects its meetings to in one click (design
/// `docs/plans/2026-12-08-connect-ai.md` §3): each starts the bundled
/// `kleoth mcp` (read-only) when it wants to read a meeting.
public enum AIApp: String, CaseIterable, Sendable, Identifiable {
    case claudeCode = "claude_code"
    case claudeDesktop = "claude_desktop"
    case cursor
    case codex

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .codex: "Codex"
        }
    }

    /// What it takes for the app to see a change (its docs: Claude Desktop
    /// and Cursor read their config at launch).
    public var afterConnecting: String {
        switch self {
        case .claudeCode: "Start a new Claude Code session to use it."
        case .claudeDesktop: "Quit and reopen Claude Desktop to use it."
        case .cursor: "Restart Cursor to use it."
        case .codex: "Start a new Codex session to use it."
        }
    }

    /// The config file, from the home folder, as Settings names it.
    public var configPath: String {
        switch self {
        case .claudeCode: ".claude.json"
        case .claudeDesktop: "Library/Application Support/Claude/claude_desktop_config.json"
        case .cursor: ".cursor/mcp.json"
        case .codex: ".codex/config.toml"
        }
    }
}

/// How an AI app starts Kleoth's MCP server: the tool inside the RUNNING
/// app (`Contents/Helpers/kleoth`) with `mcp`, and `--dir` when the app's
/// meetings folder is not the one the tool finds by itself.
public struct MCPServerLaunch: Sendable, Equatable {
    /// The server's name in every app's config.
    public static let name = "kleoth"

    public var command: String
    public var arguments: [String]

    public init(tool: URL, folder: String?) {
        command = tool.path
        arguments = ["mcp"] + (folder.map { ["--dir", $0] } ?? [])
    }
}

/// One AI app's state, as Settings shows it.
public enum AIAppConnection: Sendable, Equatable {
    /// Not on this Mac, and its config names no Kleoth.
    case notInstalled
    case notConnected
    /// Its `kleoth` entry starts exactly this app's tool, with these arguments.
    case connected
    /// Its `kleoth` entry starts something else: an older copy of the app, a
    /// moved one, another meetings folder. Connect replaces it.
    case otherLaunch(command: String)
    /// Its config can't be read (not JSON, the CLI failed): Kleoth leaves it alone.
    case unreadable(String)

    public var isConnected: Bool { self == .connected }
}

/// Why Connect or Disconnect did nothing, in the words Settings shows.
public struct AIAppConnectError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Where the apps and their configs are. Everything is injected, so tests run
/// in a scratch home with stub CLIs and never touch a real config.
public struct AIAppEnvironment: Sendable {
    public var home: URL
    /// `CODEX_HOME` when set (Codex's own override), passed to its CLI.
    public var codexHome: URL?
    /// The `claude` and `codex` CLIs, when found (`ToolLocator`).
    public var claudeCode: URL?
    public var codex: URL?
    /// The desktop apps found on this Mac (the app asks Launch Services).
    public var installedApps: Set<AIApp>
    public var runner: any ProcessRunner
    /// What the CLIs run with (`ToolLocator.environment()`).
    public var toolEnvironment: [String: String]

    public init(home: URL, codexHome: URL?, claudeCode: URL?, codex: URL?, installedApps: Set<AIApp>,
                runner: any ProcessRunner, toolEnvironment: [String: String]) {
        self.home = home
        self.codexHome = codexHome
        self.claudeCode = claudeCode
        self.codex = codex
        self.installedApps = installedApps
        self.runner = runner
        self.toolEnvironment = toolEnvironment
    }

    /// This Mac's: the real home, the CLIs `ToolLocator` finds, `CODEX_HOME`
    /// from the environment. `installedApps` comes from the caller.
    public static func standard(installedApps: Set<AIApp>, runner: any ProcessRunner = FoundationProcessRunner()) -> AIAppEnvironment {
        let locator = ToolLocator.standard
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return AIAppEnvironment(
            home: FileManager.default.homeDirectoryForCurrentUser, codexHome: codexHome,
            claudeCode: locator.find("claude"), codex: locator.find("codex"),
            installedApps: installedApps, runner: runner, toolEnvironment: locator.environment())
    }
}

/// Reads each app's state and connects or disconnects Kleoth (design §3).
/// Claude Code and Codex are changed through their own CLIs (`mcp add` /
/// `mcp remove`), which own their files; Claude Desktop's and Cursor's JSON
/// files are edited in place: every other key kept, written atomically, the
/// first version backed up beside it once (`.kleoth-backup`), and a file
/// that isn't JSON refused untouched.
public struct AIAppConnector: Sendable {
    public var environment: AIAppEnvironment
    /// The longest a CLI may take.
    public var timeout: TimeInterval = 30

    public init(environment: AIAppEnvironment) {
        self.environment = environment
    }

    /// Questions to try once connected (Settings copies them).
    public static let exampleQuestions = [
        "What did we decide in my meetings this week?",
        "Which action items from yesterday's meetings are mine?",
        "Find the meeting where we talked about the budget and summarize it.",
        "What did I promise to send after my last call?",
    ]

    // MARK: - State

    public func status(_ app: AIApp, launch: MCPServerLaunch) async -> AIAppConnection {
        switch app {
        case .claudeDesktop, .cursor:
            let installed = environment.installedApps.contains(app)
            do {
                guard let entry = try jsonFile(app).entry() else { return installed ? .notConnected : .notInstalled }
                return Self.compare(entry, with: launch)
            } catch {
                return .unreadable(message(error))
            }
        case .claudeCode:
            do {
                guard let entry = try claudeCodeEntry() else {
                    return environment.claudeCode == nil ? .notInstalled : .notConnected
                }
                return Self.compare(entry, with: launch)
            } catch {
                return .unreadable(message(error))
            }
        case .codex:
            guard let codex = environment.codex else { return .notInstalled }
            do {
                let result = try await run(codex, ["mcp", "get", MCPServerLaunch.name, "--json"], codexHome: true)
                if result.status != 0 {
                    let said = result.stderrText + result.stdoutText
                    if said.contains("No MCP server named") { return .notConnected }
                    return .unreadable("Codex couldn't say: \(Self.lastLine(result))")
                }
                guard let object = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
                      let transport = object["transport"] as? [String: Any] else {
                    return .unreadable("Codex's answer about its MCP servers couldn't be read.")
                }
                return Self.compare(transport, with: launch)
            } catch {
                return .unreadable(message(error))
            }
        }
    }

    // MARK: - Changes

    /// Adds (or replaces) the app's `kleoth` server with `launch`.
    public func connect(_ app: AIApp, launch: MCPServerLaunch) async throws {
        switch app {
        case .claudeDesktop, .cursor:
            try jsonFile(app).setEntry(launch)
        case .claudeCode:
            let claude = try cli(environment.claudeCode, app)
            // `mcp add` refuses a name that exists: the old entry goes first
            // (its "not found" when there is none is fine).
            _ = try await run(claude, ["mcp", "remove", "--scope", "user", MCPServerLaunch.name])
            let added = try await run(claude, ["mcp", "add", "--scope", "user", MCPServerLaunch.name, "--", launch.command]
                                      + launch.arguments)
            guard added.status == 0 else { throw AIAppConnectError("Claude Code refused: \(Self.lastLine(added))") }
        case .codex:
            let codex = try cli(environment.codex, app)
            // Codex's `mcp add` replaces an entry of the same name (probed, 0.163.0).
            let added = try await run(codex, ["mcp", "add", MCPServerLaunch.name, "--", launch.command] + launch.arguments,
                                      codexHome: true)
            guard added.status == 0 else { throw AIAppConnectError("Codex refused: \(Self.lastLine(added))") }
        }
    }

    /// Removes the app's `kleoth` server; nothing else is touched, and a
    /// config that doesn't exist is not created.
    public func disconnect(_ app: AIApp) async throws {
        switch app {
        case .claudeDesktop, .cursor:
            try jsonFile(app).removeEntry()
        case .claudeCode:
            let claude = try cli(environment.claudeCode, app)
            let removed = try await run(claude, ["mcp", "remove", "--scope", "user", MCPServerLaunch.name])
            // Nothing to remove = `No MCP server named "kleoth" in user scope`,
            // exit 1 (probed with a scratch HOME, claude 2.1.339).
            if removed.status != 0, !(removed.stderrText + removed.stdoutText).contains("No MCP server named") {
                throw AIAppConnectError("Claude Code refused: \(Self.lastLine(removed))")
            }
        case .codex:
            let codex = try cli(environment.codex, app)
            let removed = try await run(codex, ["mcp", "remove", MCPServerLaunch.name], codexHome: true)
            if removed.status != 0, !(removed.stderrText + removed.stdoutText).contains("No MCP server named") {
                throw AIAppConnectError("Codex refused: \(Self.lastLine(removed))")
            }
        }
    }

    // MARK: - Private

    /// An entry's `command` and `args` against `launch` (other keys, such as
    /// Claude Code's `type` and `env`, don't matter).
    static func compare(_ entry: [String: Any], with launch: MCPServerLaunch) -> AIAppConnection {
        let command = entry["command"] as? String ?? ""
        let arguments = entry["args"] as? [String] ?? []
        if command == launch.command, arguments == launch.arguments { return .connected }
        return .otherLaunch(command: command)
    }

    func jsonFile(_ app: AIApp) -> MCPJSONConfig {
        MCPJSONConfig(url: environment.home.appendingPathComponent(app.configPath),
                      display: "~/\(app.configPath)", stdioType: app == .cursor)
    }

    /// Claude Code's user-scope entry: `mcpServers.kleoth` at the top of
    /// `~/.claude.json` (where `claude mcp add --scope user` writes it). Read only.
    func claudeCodeEntry() throws -> [String: Any]? {
        let file = MCPJSONConfig(url: environment.home.appendingPathComponent(AIApp.claudeCode.configPath),
                                 display: "~/\(AIApp.claudeCode.configPath)", stdioType: true)
        return try file.entry()
    }

    private func cli(_ url: URL?, _ app: AIApp) throws -> URL {
        guard let url else {
            let name = app == .codex ? "codex" : "claude"
            throw AIAppConnectError("\(app.title)'s `\(name)` command wasn't found on this Mac.")
        }
        return url
    }

    private func run(_ executable: URL, _ arguments: [String], codexHome: Bool = false) async throws -> ProcessResult {
        var env = environment.toolEnvironment
        if codexHome, let home = environment.codexHome { env["CODEX_HOME"] = home.path }
        do {
            return try await environment.runner.run(executable: executable, arguments: arguments, stdin: nil,
                                                    environment: env, timeout: timeout)
        } catch ProviderError.timedOut {
            throw AIAppConnectError("\(executable.lastPathComponent) didn't answer within \(Int(timeout)) s.")
        }
    }

    private func message(_ error: any Error) -> String {
        (error as? AIAppConnectError)?.message ?? error.localizedDescription
    }

    static func lastLine(_ result: ProcessResult) -> String {
        AfterMeetingText.lastLine(of: result.stderrText, limit: 200)
            ?? AfterMeetingText.lastLine(of: result.stdoutText, limit: 200)
            ?? "exit \(result.status)"
    }
}

/// One app's JSON config with an `mcpServers` object (Claude Desktop,
/// Cursor; read only for Claude Code). Edits keep every other key, write
/// atomically through a link to the real file, keep the file's permissions,
/// and back the first version up beside it, once.
struct MCPJSONConfig {
    static let backupSuffix = ".kleoth-backup"

    let url: URL
    /// `~/…`, for messages.
    let display: String
    /// Cursor's documented entry carries `"type": "stdio"`; Claude Desktop's doesn't.
    let stdioType: Bool

    /// The `kleoth` entry; nil when the file or the entry isn't there.
    func entry() throws -> [String: Any]? {
        let (object, _) = try load()
        return (object["mcpServers"] as? [String: Any])?[MCPServerLaunch.name] as? [String: Any]
    }

    func setEntry(_ launch: MCPServerLaunch) throws {
        var (object, original) = try load()
        var servers = object["mcpServers"] as? [String: Any] ?? [:]
        var entry: [String: Any] = ["command": launch.command, "args": launch.arguments]
        if stdioType { entry["type"] = "stdio" }
        servers[MCPServerLaunch.name] = entry
        object["mcpServers"] = servers
        try save(object, original: original)
    }

    func removeEntry() throws {
        var (object, original) = try load()
        guard original != nil, var servers = object["mcpServers"] as? [String: Any],
              servers[MCPServerLaunch.name] != nil else { return }
        servers[MCPServerLaunch.name] = nil
        object["mcpServers"] = servers
        try save(object, original: original)
    }

    /// The file through any link.
    private var target: URL { url.resolvingSymlinksInPath() }

    private func load() throws -> (object: [String: Any], original: Data?) {
        let target = self.target
        guard FileManager.default.fileExists(atPath: target.path) else { return ([:], nil) }
        let data: Data
        do {
            data = try Data(contentsOf: target)
        } catch {
            throw AIAppConnectError("\(display) couldn't be read: \(error.localizedDescription)")
        }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ([:], data)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIAppConnectError("\(display) isn't plain JSON, so Kleoth leaves it alone: fix it (or move it away), then try again.")
        }
        if let servers = object["mcpServers"], !(servers is [String: Any]) {
            throw AIAppConnectError("\(display) has an mcpServers that isn't an object, so Kleoth leaves it alone.")
        }
        return (object, data)
    }

    private func save(_ object: [String: Any], original: Data?) throws {
        let target = self.target
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let mode = (try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) ?? 0o600
            if let original {
                let backup = URL(fileURLWithPath: target.path + Self.backupSuffix)
                if !fm.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .atomic)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                }
            }
            var data = try JSONSerialization.data(withJSONObject: object,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            try data.write(to: target, options: .atomic)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
        } catch {
            throw AIAppConnectError("Couldn't write \(display): \(error.localizedDescription)")
        }
    }
}
