import SwiftUI
import AppKit
import KleothCore

/// Settings → Meetings: "Use in AI apps" (meetings-MCP design §8). The
/// `kleoth` tool ships inside the app (`Contents/Helpers/kleoth`); these
/// buttons copy what an MCP app needs to start it. Nothing is installed or
/// changed anywhere: the user pastes it into the AI app themselves.
struct SettingsMeetingsMCPSection: View {
    @EnvironmentObject private var controller: RecordingController
    @State private var copied: Copied?
    @State private var resetTask: Task<Void, Never>?

    private enum Copied { case command, json }

    var body: some View {
        Section {
            if BundledTool.isTranslocated {
                Text("Move Kleoth to the Applications folder and open it from there first: macOS is running it from a temporary copy, and an AI app could not start the tool from that path later.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let tool = BundledTool.url {
                LabeledContent("Claude Code") {
                    Button(copied == .command ? "Copied" : "Copy Command") {
                        copy(Self.claudeCodeCommand(tool: tool, folder: folderArgument()), as: .command)
                    }
                }
                LabeledContent("Claude Desktop, Cursor, others") {
                    Button(copied == .json ? "Copied" : "Copy JSON") {
                        copy(Self.jsonConfig(tool: tool, folder: folderArgument()), as: .json)
                    }
                }
            } else {
                Text("This build of Kleoth has no kleoth tool inside it. Build the app with app/make-app.sh, or use `swift run kleoth mcp` from the repository.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Use in AI apps")
        } footer: {
            Text("Claude Code, Claude Desktop, Cursor and other apps that speak MCP can search and read your meetings — titles, summaries, action items and transcripts — through the kleoth tool inside Kleoth. It only reads, and it runs on this Mac; the AI app sends what it reads to its own model. Paste the command into Terminal, or the JSON into the app's MCP settings. Search keeps a cache of your meetings' words in ~/Library/Caches/dev.kleoth.app/search-v1 (readable by you only; a deleted meeting's words go with it).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, KleothMetrics.spacingXS)
        }
    }

    /// The meetings folder, when it is not the one the tool finds by itself
    /// (`output_dir` in `~/.config/kleoth/config.json`, else `~/Kleoth`): the
    /// tool cannot read the app's Keychain, so it is told. Read when a button
    /// is pressed, so a config change since launch counts.
    private func folderArgument() -> String? {
        let folder = controller.settings.outputDir.standardizedFileURL.path
        let toolDefault = KleothCore.Settings.load().outputDir.standardizedFileURL.path
        return folder == toolDefault ? nil : folder
    }

    /// `claude mcp add` alone adds the server for the folder it runs in only
    /// (scope `local`); `--scope user` makes the meetings available in every
    /// folder, which is what a meetings tool is for.
    static func claudeCodeCommand(tool: URL, folder: String?) -> String {
        var command = "claude mcp add --scope user kleoth -- \(shellQuoted(tool.path)) mcp"
        if let folder { command += " --dir \(shellQuoted(folder))" }
        return command
    }

    static func jsonConfig(tool: URL, folder: String?) -> String {
        var args: [JSONValue] = ["mcp"]
        if let folder { args += ["--dir", .string(folder)] }
        let config: JSONValue = ["mcpServers": ["kleoth": ["command": .string(tool.path), "args": .array(args)]]]
        return config.prettyString()
    }

    static func shellQuoted(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+")
        if text.unicodeScalars.allSatisfy({ safe.contains($0) }) { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func copy(_ text: String, as kind: Copied) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copied = kind
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            copied = nil
        }
    }
}
