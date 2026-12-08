import AppKit
import KleothCore
import SwiftUI

/// Settings → AI Apps (design 2026-12-08 §3): connect Kleoth's meetings to
/// Claude Code, Claude Desktop, Cursor and Codex in one click each. Replaces
/// the meetings-MCP design's "copy the command" section; the JSON stays one
/// click away for any other MCP app.
struct SettingsAIAppsSection: View {
    @ObservedObject private var apps = AIAppsController.shared
    @State private var copied: String?
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Group {
            Section {
                if BundledTool.isTranslocated {
                    Text("Move Kleoth to the Applications folder and open it from there first: macOS is running it from a temporary copy, and an AI app could not start the tool from that path later.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if apps.launch == nil && !DemoMode.isOn {
                    Text("This build of Kleoth has no kleoth tool inside it. Build the app with app/make-app.sh, or use `swift run kleoth mcp` from the repository.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(AIApp.allCases) { app in
                        row(app)
                    }
                    LabeledContent {
                        Button(copied == "json" ? "Copied" : "Copy JSON") {
                            if let launch = apps.launch { copy(Self.jsonConfig(launch), as: "json") }
                        }
                        .disabled(apps.launch == nil)
                    } label: {
                        Text("Other MCP apps")
                        Text("Paste it into the app's MCP settings.")
                    }
                }
            } header: {
                HStack {
                    Text("Connect your meetings")
                    Spacer()
                    if apps.isRefreshing { ProgressView().controlSize(.mini) }
                }
            } footer: {
                captionFooter("Claude Code, Claude Desktop, Cursor and Codex can search and read your meetings — titles, summaries, action items and transcripts — through the kleoth tool inside Kleoth. It only reads, and it runs on this Mac; the AI app sends what it reads to its own model. Connect adds a \"kleoth\" server to that app's settings and changes nothing else in them (Claude Desktop's and Cursor's file is backed up once beside itself, as .kleoth-backup); Disconnect takes it out again. Search keeps a cache of your meetings' words in ~/Library/Caches/dev.kleoth.app/search-v1 (readable by you only).")
            }
            .id(SettingsAnchor.aiApps)

            if !apps.connectedApps.isEmpty {
                Section {
                    ForEach(AIAppConnector.exampleQuestions, id: \.self) { question in
                        LabeledContent {
                            Button(copied == question ? "Copied" : "Copy") { copy(question, as: question) }
                        } label: {
                            Text(question)
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text("Try asking")
                } footer: {
                    captionFooter("Ask in a new session of a connected app: it finds the meetings, then reads the ones it needs.")
                }
            }
        }
        .onAppear { apps.refresh() }
    }

    private func row(_ app: AIApp) -> some View {
        let state = apps.states[app]
        let busy = apps.busy.contains(app)
        return VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingS) {
                    if busy { ProgressView().controlSize(.small) }
                    switch state {
                    case .connected?:
                        Button("Disconnect") { apps.disconnect(app) }
                    case .otherLaunch?:
                        Button("Disconnect") { apps.disconnect(app) }
                        Button("Connect") { apps.connect(app) }
                            .help("Point it at this copy of Kleoth.")
                    case .notConnected?:
                        Button("Connect") { apps.connect(app) }
                    case .notInstalled?, .unreadable?, nil:
                        EmptyView()
                    }
                }
                .disabled(busy || DemoMode.isOn)
            } label: {
                Text(app.title)
                Text(Self.describe(state))
            }
            if let note = apps.notes[app] {
                Label(note.text, systemImage: note.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(note.failed ? AnyShapeStyle(KleothPalette.failureTint) : AnyShapeStyle(.secondary))
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
    }

    static func describe(_ state: AIAppConnection?) -> String {
        switch state {
        case nil: "Looking…"
        case .notInstalled?: "Not installed"
        case .notConnected?: "Not connected"
        case .connected?: "Connected"
        case let .otherLaunch(command)?:
            command.hasSuffix("/Contents/Helpers/kleoth")
                ? "Connected to an old path: \((command as NSString).abbreviatingWithTildeInPath)"
                : "Connected to another kleoth: \((command as NSString).abbreviatingWithTildeInPath)"
        case let .unreadable(why)?: why
        }
    }

    /// The `mcpServers` JSON any other MCP app takes.
    static func jsonConfig(_ launch: MCPServerLaunch) -> String {
        let args: [JSONValue] = launch.arguments.map { .string($0) }
        let config: JSONValue = ["mcpServers": [MCPServerLaunch.name: ["command": .string(launch.command), "args": .array(args)]]]
        return config.prettyString()
    }

    private func copy(_ text: String, as id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = id
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            copied = nil
        }
    }

    private func captionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, KleothMetrics.spacingXS)
    }
}
