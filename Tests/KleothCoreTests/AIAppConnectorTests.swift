import Foundation
import Testing
@testable import KleothCore

/// Connect Kleoth to AI apps (design 2026-12-08 §3). Every test works in a
/// scratch home with stub CLIs: no real AI app's config is ever read or written.
@Suite struct AIAppConnectorTests {
    let launch = MCPServerLaunch(tool: URL(fileURLWithPath: "/Applications/Invented Kleoth.app/Contents/Helpers/kleoth"),
                                 folder: "/tmp/Invented Meetings")

    final class Scratch {
        let home: URL
        init() throws {
            home = FileManager.default.temporaryDirectory
                .appendingPathComponent("kleoth-aiapps-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: home) }

        func url(_ relative: String) -> URL { home.appendingPathComponent(relative) }

        func write(_ relative: String, _ text: String) throws {
            let url = url(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func json(_ relative: String) throws -> [String: Any] {
            let data = try Data(contentsOf: url(relative))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    func connector(_ scratch: Scratch, installed: Set<AIApp> = Set(AIApp.allCases),
                   runner: any ProcessRunner = MockProcessRunner(stdout: ""),
                   claude: Bool = true, codex: Bool = true, codexHome: URL? = nil) -> AIAppConnector {
        AIAppConnector(environment: AIAppEnvironment(
            home: scratch.home,
            codexHome: codexHome,
            claudeCode: claude ? URL(fileURLWithPath: "/usr/local/bin/claude") : nil,
            codex: codex ? URL(fileURLWithPath: "/usr/local/bin/codex") : nil,
            installedApps: installed,
            runner: runner,
            toolEnvironment: ["HOME": scratch.home.path, "PATH": "/usr/bin:/bin"]))
    }

    // MARK: - The launch

    @Test func theLaunchIsTheBundledToolWithItsFolder() {
        #expect(launch.command == "/Applications/Invented Kleoth.app/Contents/Helpers/kleoth")
        #expect(launch.arguments == ["mcp", "--dir", "/tmp/Invented Meetings"])
        let plain = MCPServerLaunch(tool: URL(fileURLWithPath: "/Applications/Kleoth.app/Contents/Helpers/kleoth"), folder: nil)
        #expect(plain.arguments == ["mcp"])
        #expect(MCPServerLaunch.name == "kleoth")
    }

    // MARK: - JSON configs (Claude Desktop, Cursor)

    @Test func claudeDesktopConnectsIntoANewFile() async throws {
        let scratch = try Scratch()
        let connector = connector(scratch)
        #expect(await connector.status(.claudeDesktop, launch: launch) == .notConnected)
        try await connector.connect(.claudeDesktop, launch: launch)
        let file = "Library/Application Support/Claude/claude_desktop_config.json"
        let entry = try #require((try scratch.json(file)["mcpServers"] as? [String: Any])?["kleoth"] as? [String: Any])
        #expect(entry["command"] as? String == launch.command)
        #expect(entry["args"] as? [String] == launch.arguments)
        #expect(entry["type"] == nil)                                   // Claude Desktop's documented shape
        #expect(await connector.status(.claudeDesktop, launch: launch) == .connected)
        // Nothing was there before: no backup.
        #expect(!FileManager.default.fileExists(atPath: scratch.url(file + ".kleoth-backup").path))
    }

    @Test func anExistingFileKeepsEverythingElseAndIsBackedUpOnce() async throws {
        let scratch = try Scratch()
        let file = "Library/Application Support/Claude/claude_desktop_config.json"
        let original = #"{"globalShortcut": "Alt+Space", "mcpServers": {"invented-notes": {"command": "/opt/invented/notes", "args": ["serve"]}}}"#
        try scratch.write(file, original)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratch.url(file).path)
        let connector = connector(scratch)
        try await connector.connect(.claudeDesktop, launch: launch)

        let object = try scratch.json(file)
        #expect(object["globalShortcut"] as? String == "Alt+Space")
        let servers = try #require(object["mcpServers"] as? [String: Any])
        #expect((servers["invented-notes"] as? [String: Any])?["command"] as? String == "/opt/invented/notes")
        #expect(servers["kleoth"] != nil)
        let backup = scratch.url(file + ".kleoth-backup")
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        let mode = try FileManager.default.attributesOfItem(atPath: scratch.url(file).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)                                          // the file keeps its permissions

        // A second write never replaces the first backup.
        try await connector.disconnect(.claudeDesktop)
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        let after = try #require(try scratch.json(file)["mcpServers"] as? [String: Any])
        #expect(after["kleoth"] == nil && after["invented-notes"] != nil)
    }

    @Test func aFileThatIsNotJSONIsLeftAlone() async throws {
        let scratch = try Scratch()
        let file = ".cursor/mcp.json"
        let broken = "{ \"mcpServers\": { // a comment Cursor may accept\n"
        try scratch.write(file, broken)
        let connector = connector(scratch)
        guard case .unreadable(let why) = await connector.status(.cursor, launch: launch) else {
            Issue.record("expected unreadable"); return
        }
        #expect(why.contains("~/.cursor/mcp.json"))
        await #expect(throws: AIAppConnectError.self) { try await connector.connect(.cursor, launch: launch) }
        await #expect(throws: AIAppConnectError.self) { try await connector.disconnect(.cursor) }
        #expect(try String(contentsOf: scratch.url(file), encoding: .utf8) == broken)
        #expect(!FileManager.default.fileExists(atPath: scratch.url(file + ".kleoth-backup").path))
        // mcpServers that is not an object is refused the same way.
        try scratch.write(file, #"{"mcpServers": ["invented"]}"#)
        await #expect(throws: AIAppConnectError.self) { try await connector.connect(.cursor, launch: launch) }
    }

    @Test func cursorGetsItsStdioTypeAndAnOldPathIsSaidAndReplaced() async throws {
        let scratch = try Scratch()
        let file = ".cursor/mcp.json"
        try scratch.write(file, #"{"mcpServers": {"kleoth": {"type": "stdio", "command": "/Users/invented/Downloads/Kleoth.app/Contents/Helpers/kleoth", "args": ["mcp"]}}}"#)
        let connector = connector(scratch)
        #expect(await connector.status(.cursor, launch: launch)
                == .otherLaunch(command: "/Users/invented/Downloads/Kleoth.app/Contents/Helpers/kleoth"))
        try await connector.connect(.cursor, launch: launch)
        let entry = try #require((try scratch.json(file)["mcpServers"] as? [String: Any])?["kleoth"] as? [String: Any])
        #expect(entry["type"] as? String == "stdio")
        #expect(entry["command"] as? String == launch.command)
        #expect(await connector.status(.cursor, launch: launch) == .connected)
        // Other arguments (another meetings folder) are another launch too.
        let other = MCPServerLaunch(tool: URL(fileURLWithPath: launch.command), folder: nil)
        #expect(await connector.status(.cursor, launch: other) == .otherLaunch(command: launch.command))
    }

    @Test func notInstalledUnlessItsConfigNamesKleoth() async throws {
        let scratch = try Scratch()
        let connector = connector(scratch, installed: [])
        #expect(await connector.status(.cursor, launch: launch) == .notInstalled)
        #expect(await connector.status(.claudeDesktop, launch: launch) == .notInstalled)
        // A config left behind that names Kleoth still shows, so it can be disconnected.
        try scratch.write(".cursor/mcp.json", #"{"mcpServers": {"kleoth": {"command": "/x/kleoth", "args": ["mcp"]}}}"#)
        #expect(await connector.status(.cursor, launch: launch) == .otherLaunch(command: "/x/kleoth"))
        // Disconnecting where nothing is creates nothing.
        try await connector.disconnect(.claudeDesktop)
        #expect(!FileManager.default.fileExists(atPath: scratch.url("Library/Application Support/Claude").path))
    }

    @Test func aLinkedConfigIsWrittenThroughItsLink() async throws {
        let scratch = try Scratch()
        try scratch.write("dotfiles/cursor-mcp.json", #"{"mcpServers": {}}"#)
        try FileManager.default.createDirectory(at: scratch.url(".cursor"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: scratch.url(".cursor/mcp.json"), withDestinationURL: scratch.url("dotfiles/cursor-mcp.json"))
        try await connector(scratch).connect(.cursor, launch: launch)
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: scratch.url(".cursor/mcp.json").path)
        #expect(link == scratch.url("dotfiles/cursor-mcp.json").path)
        #expect(((try scratch.json("dotfiles/cursor-mcp.json")["mcpServers"] as? [String: Any])?["kleoth"]) != nil)
    }

    // MARK: - Claude Code (its CLI writes; Kleoth reads ~/.claude.json)

    @Test func claudeCodeConnectsThroughItsCLIAtUserScope() async throws {
        let scratch = try Scratch()
        let runner = MockProcessRunner(results: [
            // What `claude` 2.1.339 prints for an entry that isn't there (probed with a scratch HOME, review §14 item 5).
            .success(ProcessResult(stdout: Data(), stderr: Data("No MCP server named \"kleoth\" in user scope\n".utf8), status: 1)),
            .success(ProcessResult(stdout: Data("Added stdio MCP server kleoth to user config\n".utf8), stderr: Data(), status: 0)),
        ])
        let connector = connector(scratch, runner: runner)
        #expect(await connector.status(.claudeCode, launch: launch) == .notConnected)
        try await connector.connect(.claudeCode, launch: launch)
        #expect(runner.calls.map(\.arguments) == [
            ["mcp", "remove", "--scope", "user", "kleoth"],
            ["mcp", "add", "--scope", "user", "kleoth", "--", launch.command, "mcp", "--dir", "/tmp/Invented Meetings"],
        ])
        #expect(runner.calls.allSatisfy { $0.executable.path == "/usr/local/bin/claude" && $0.environment["HOME"] == scratch.home.path })

        // What the CLI wrote is read back from ~/.claude.json (user scope = top level).
        try scratch.write(".claude.json", #"{"numStartups": 3, "mcpServers": {"kleoth": {"type": "stdio", "command": "\#(launch.command)", "args": ["mcp", "--dir", "/tmp/Invented Meetings"], "env": {}}}, "projects": {}}"#)
        #expect(await connector.status(.claudeCode, launch: launch) == .connected)
    }

    @Test func claudeCodeFailureSaysItsLastLineAndNoCLIIsNotInstalled() async throws {
        let scratch = try Scratch()
        let runner = MockProcessRunner(results: [
            .success(ProcessResult(stdout: Data(), stderr: Data(), status: 0)),
            .success(ProcessResult(stdout: Data(), stderr: Data("warning\nInvalid scope: user-invented\n".utf8), status: 1)),
        ])
        do {
            try await connector(scratch, runner: runner).connect(.claudeCode, launch: launch)
            Issue.record("expected a failure")
        } catch let error as AIAppConnectError {
            #expect(error.message.contains("Invalid scope: user-invented"))
        }
        let none = connector(scratch, claude: false)
        #expect(await none.status(.claudeCode, launch: launch) == .notInstalled)
        await #expect(throws: AIAppConnectError.self) { try await none.connect(.claudeCode, launch: launch) }
    }

    @Test func claudeCodeDisconnectRemovesAtUserScope() async throws {
        let scratch = try Scratch()
        let runner = MockProcessRunner(stdout: "Removed MCP server kleoth from user config\n")
        try await connector(scratch, runner: runner).disconnect(.claudeCode)
        #expect(runner.calls.map(\.arguments) == [["mcp", "remove", "--scope", "user", "kleoth"]])
        // Nothing to remove: `claude` 2.1.339 says so and exits 1, which is not a failure.
        let absent = MockProcessRunner(results: [
            .success(ProcessResult(stdout: Data(), stderr: Data("No MCP server named \"kleoth\" in user scope\n".utf8), status: 1)),
        ])
        try await connector(scratch, runner: absent).disconnect(.claudeCode)
        // Any other refusal is one.
        let refused = MockProcessRunner(results: [
            .success(ProcessResult(stdout: Data(), stderr: Data("Invented failure writing the config\n".utf8), status: 1)),
        ])
        await #expect(throws: AIAppConnectError.self) { try await connector(scratch, runner: refused).disconnect(.claudeCode) }
    }

    // MARK: - Codex (its CLI reads and writes)

    @Test func codexStatusComesFromItsOwnCLI() async throws {
        let scratch = try Scratch()
        let codexHome = scratch.url("invented-codex-home")
        let present = """
        {"name": "kleoth", "enabled": true, "transport": {"type": "stdio", "command": "\(launch.command)",
         "args": ["mcp", "--dir", "/tmp/Invented Meetings"], "env": null}}
        """
        let runner = MockProcessRunner(results: [
            .success(ProcessResult(stdout: Data(present.utf8), stderr: Data(), status: 0)),
            .success(ProcessResult(stdout: Data(), stderr: Data("Error: No MCP server named 'kleoth' found.\n".utf8), status: 1)),
            .success(ProcessResult(stdout: Data(), stderr: Data("Error: invented config error\n".utf8), status: 1)),
        ])
        let connector = connector(scratch, runner: runner, codexHome: codexHome)
        #expect(await connector.status(.codex, launch: launch) == .connected)
        #expect(await connector.status(.codex, launch: launch) == .notConnected)
        guard case .unreadable(let why) = await connector.status(.codex, launch: launch) else {
            Issue.record("expected unreadable"); return
        }
        #expect(why.contains("invented config error"))
        #expect(runner.calls.first?.arguments == ["mcp", "get", "kleoth", "--json"])
        #expect(runner.calls.first?.environment["CODEX_HOME"] == codexHome.path)
        #expect(await self.connector(scratch, codex: false).status(.codex, launch: launch) == .notInstalled)
    }

    @Test func codexConnectsAndDisconnectsThroughItsCLI() async throws {
        let scratch = try Scratch()
        let runner = MockProcessRunner(stdout: "Added global MCP server 'kleoth'.\n")
        let connector = connector(scratch, runner: runner)
        try await connector.connect(.codex, launch: launch)
        try await connector.disconnect(.codex)
        #expect(runner.calls.map(\.arguments) == [
            ["mcp", "add", "kleoth", "--", launch.command, "mcp", "--dir", "/tmp/Invented Meetings"],
            ["mcp", "remove", "kleoth"],
        ])
        #expect(runner.calls.first?.environment["CODEX_HOME"] == nil)    // only when set
    }

    // MARK: - What to ask once connected

    @Test func exampleQuestionsAreGenericAndCopyable() {
        #expect(AIAppConnector.exampleQuestions.count >= 3 && AIAppConnector.exampleQuestions.count <= 4)
        #expect(AIAppConnector.exampleQuestions.allSatisfy { !$0.isEmpty && $0.count < 120 })
    }
}
