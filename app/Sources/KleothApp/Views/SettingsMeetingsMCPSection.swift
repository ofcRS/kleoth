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
            if let tool = Self.toolURL {
                LabeledContent("Claude Code") {
                    Button(copied == .command ? "Copied" : "Copy Command") {
                        copy(Self.claudeCodeCommand(tool: tool, folder: folderArgument), as: .command)
                    }
                }
                LabeledContent("Claude Desktop, Cursor, others") {
                    Button(copied == .json ? "Copied" : "Copy JSON") {
                        copy(Self.jsonConfig(tool: tool, folder: folderArgument), as: .json)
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
            Text("Claude Code, Claude Desktop, Cursor and other apps that speak MCP can search and read your meetings — titles, summaries, action items and transcripts — through the kleoth tool inside Kleoth. It only reads, and it runs on this Mac; the AI app sends what it reads to its own model. Paste the command into Terminal, or the JSON into the app's MCP settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, KleothMetrics.spacingXS)
        }
    }

    /// `Contents/Helpers/kleoth`, when this app has it.
    static var toolURL: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/kleoth")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The meetings folder, when it is not the tool's own default (`~/Kleoth`):
    /// the tool cannot read the app's Keychain, so it is told.
    private var folderArgument: String? {
        let folder = controller.settings.outputDir.standardizedFileURL.path
        let standard = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Kleoth", isDirectory: true).standardizedFileURL.path
        return folder == standard ? nil : folder
    }

    static func claudeCodeCommand(tool: URL, folder: String?) -> String {
        var command = "claude mcp add kleoth -- \(shellQuoted(tool.path)) mcp"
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
