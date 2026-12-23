import AppKit
import KleothCore
import SwiftUI

/// Settings → AI and Keys: the AI apps that can read your meetings, each
/// connected in one click (design 2026-12-08 §3). What they read, the JSON for
/// any other MCP app and questions to try are behind "How this works".
struct SettingsAIAppsSection: View {
    @ObservedObject private var apps = AIAppsController.shared

    private static let title = "Apps that can read your meetings"

    var body: some View {
        Section {
            if BundledTool.isTranslocated {
                Text(SettingsText.temporaryCopy)
                    .foregroundStyle(.secondary)
            } else if apps.launch == nil && !DemoMode.isOn {
                Text(LocalizedStringKey(SettingsText.noTool))   // `kleoth` as code
                    .foregroundStyle(.secondary)
            } else {
                ForEach(AIApp.allCases) { row($0) }
            }
        } header: {
            SettingsSectionHeader(
                Self.title, line: SettingsText.aiApps,
                help: SettingsHelpPopover(about: Self.title, text: SettingsHelp.aiApps, extra: AnyView(SettingsAIAppsHelp()))
            ) {
                if apps.isRefreshing { ProgressView().controlSize(.mini) }
            }
        }
        .onAppear { apps.refresh() }
    }

    @ViewBuilder
    private func row(_ app: AIApp) -> some View {
        let state = apps.states[app]
        let busy = apps.busy.contains(app)
        LabeledContent {
            HStack(spacing: KleothMetrics.spacingS) {
                if busy { ProgressView().controlSize(.small) }
                if state == .connected {
                    KleothStatusLabel("Connected", systemImage: "checkmark.circle.fill", tone: .success)
                }
                Group {
                    switch state {
                    case .connected?:
                        Button("Disconnect") { apps.disconnect(app) }
                            .accessibilityLabel("Disconnect \(app.title)")
                    case .otherLaunch?:
                        Button("Disconnect") { apps.disconnect(app) }
                            .accessibilityLabel("Disconnect \(app.title)")
                        Button("Connect") { apps.connect(app) }
                            .accessibilityLabel("Connect \(app.title)")
                            .help("Point it at this copy of Kleoth.")
                    case .notConnected?:
                        Button("Connect") { apps.connect(app) }
                            .accessibilityLabel("Connect \(app.title)")
                    case .notInstalled?, .unreadable?, nil:
                        EmptyView()
                    }
                }
                .disabled(busy || DemoMode.isOn)
            }
        } label: {
            SettingsRowLabel(app.title, Self.describe(state))
        }
        if let note = apps.notes[app] {
            Group {
                if note.failed {
                    KleothStatusLabel(note.text, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                } else {
                    Label(note.text, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .textSelection(.enabled)
        }
    }

    /// The line under an app's name; none once it is connected, which stands
    /// beside its button.
    private static func describe(_ state: AIAppConnection?) -> String? {
        switch state {
        case nil: "Looking…"
        case .notInstalled?: "Not installed"
        case .notConnected?: "Not connected"
        case .connected?: nil
        case let .otherLaunch(command)?:
            command.hasSuffix("/Contents/Helpers/kleoth")
                ? "Connected to an old path: \((command as NSString).abbreviatingWithTildeInPath)"
                : "Connected to another kleoth: \((command as NSString).abbreviatingWithTildeInPath)"
        case let .unreadable(why)?: why
        }
    }
}

/// The end of the popover: the JSON for any other MCP app and, once an app is
/// connected, questions to try.
struct SettingsAIAppsHelp: View {
    @ObservedObject private var apps = AIAppsController.shared
    @State private var copied: String?
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            Divider()
            line("Other MCP apps", SettingsText.pasteJSON, copy: "Copy JSON", id: "json") { apps.launch.map(Self.jsonConfig) }
                .disabled(apps.launch == nil)
            if !apps.connectedApps.isEmpty {
                Divider()
                SettingsRowLabel("Try asking", SettingsText.askInNewSession)
                ForEach(AIAppConnector.exampleQuestions, id: \.self) { question in
                    line(question, copy: "Copy", id: question) { question }
                }
            }
        }
        .font(KleothFont.small)
    }

    private func line(_ title: String, _ line: String? = nil, copy: String, id: String, text: @escaping () -> String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            SettingsRowLabel(title, line)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button(copied == id ? "Copied" : copy) {
                if let text = text() { self.copy(text, as: id) }
            }
            .controlSize(.small)
            .accessibilityLabel("\(copied == id ? "Copied" : copy): \(title)")
        }
    }

    /// The `mcpServers` JSON any other MCP app takes.
    private static func jsonConfig(_ launch: MCPServerLaunch) -> String {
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
}
