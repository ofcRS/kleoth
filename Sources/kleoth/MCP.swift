import ArgumentParser
import Foundation
import KleothCore

/// `kleoth mcp`: the meetings as a read-only MCP server on stdio
/// (meetings-MCP design §6).
struct MCP: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the meetings to an AI app (Claude Code, Claude Desktop, Cursor) over MCP, read only.",
        discussion: """
        Speaks the Model Context Protocol on stdin/stdout; an MCP client starts it, nobody types into it. \
        Tools: list_meetings, search_meetings, get_meeting, get_transcript, list_action_items. \
        Claude Code: claude mcp add --scope user kleoth -- <path to kleoth> mcp
        """
    )

    @OptionGroup var library: LibraryOptions

    func run() throws {
        let root = library.root
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            // Still serve: the tools then say there are no meetings, and the client shows that.
            MCPStdio.log("no meetings folder at \(root.path) (pass --dir, or set output_dir in ~/.config/kleoth/config.json)")
        }
        let index = library.searchIndex()
        let server = MeetingsMCP.server(library: library.library, index: index, version: KleothVersion.current)
        // Bring the search cache up to date while the client starts up.
        Thread.detachNewThread { index.refresh() }
        MCPStdio.run(server)
    }
}

enum KleothVersion {
    /// The app's version when this binary ships inside Kleoth.app
    /// (`Contents/Helpers/kleoth`), else "dev".
    static var current: String {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let plist = contents.appendingPathComponent("Info.plist")
        guard contents.lastPathComponent == "Contents",
              let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = info["CFBundleShortVersionString"] as? String else { return "dev" }
        return version
    }
}
