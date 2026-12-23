import AppKit
import Foundation
import KleothCore
import os

/// Settings → AI and Keys, the AI apps (design 2026-12-08 §3): each AI app's state and its
/// Connect / Disconnect, through `AIAppConnector` (KleothCore). The server
/// it writes is the tool inside THIS running app, so a moved or updated app
/// shows "connected to an old path" until Connect is pressed again.
///
/// Inert on a demo launch: nothing is read, run or written; every app shows
/// as not connected and the buttons do nothing.
@MainActor
final class AIAppsController: ObservableObject {
    static let shared = AIAppsController()

    @Published private(set) var states: [AIApp: AIAppConnection] = [:]
    @Published private(set) var busy: Set<AIApp> = []
    /// Under an app's row: what to do next after Connect, or why it failed.
    @Published private(set) var notes: [AIApp: Note] = [:]
    @Published private(set) var isRefreshing = false

    struct Note: Equatable {
        var text: String
        var failed: Bool
    }

    private let log = Logger(subsystem: "dev.kleoth", category: "MCP")
    private var refreshTask: Task<Void, Never>?

    private init() {}

    /// Bundle ids Launch Services finds the desktop apps by.
    private static let bundleIds: [AIApp: String] = [
        .claudeDesktop: "com.anthropic.claudefordesktop",
        .cursor: "com.todesktop.230313mzl4w4u92",
    ]

    /// The launch AI apps are given, or nil when this build has no tool (a
    /// `swift run` build) or macOS runs the app from a temporary copy.
    var launch: MCPServerLaunch? {
        guard !BundledTool.isTranslocated, let tool = BundledTool.url else { return nil }
        return MCPServerLaunch(tool: tool, folder: Self.folderArgument())
    }

    /// Whether any app starts this app's tool: the Overview's "AI apps" row.
    var connectedApps: [AIApp] {
        AIApp.allCases.filter { states[$0]?.isConnected == true }
    }

    /// The meetings folder, when it is not the one the tool finds by itself
    /// (`output_dir` in `~/.config/kleoth/config.json`, else `~/Kleoth`): the
    /// tool cannot read the app's Keychain, so it is told.
    static func folderArgument() -> String? {
        let folder = AppConfig.settings().outputDir.standardizedFileURL.path
        let toolDefault = AppConfig.fileSettings().outputDir.standardizedFileURL.path
        return folder == toolDefault ? nil : folder
    }

    private func connector() -> AIAppConnector {
        var installed: Set<AIApp> = []
        for (app, id) in Self.bundleIds where NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil {
            installed.insert(app)
        }
        return AIAppConnector(environment: .standard(installedApps: installed))
    }

    /// Reads every app's state off the main actor (the Codex CLI answers in
    /// about a second).
    func refresh() {
        guard !DemoMode.isOn else {
            // Else what `showInDemo` set.
            if states.isEmpty { states = Dictionary(uniqueKeysWithValues: AIApp.allCases.map { ($0, .notConnected) }) }
            return
        }
        guard let launch else { return }
        refreshTask?.cancel()
        isRefreshing = true
        let connector = connector()
        refreshTask = Task {
            let states = await Task.detached(priority: .userInitiated) { () -> [AIApp: AIAppConnection] in
                var states: [AIApp: AIAppConnection] = [:]
                for app in AIApp.allCases { states[app] = await connector.status(app, launch: launch) }
                return states
            }.value
            guard !Task.isCancelled else { return }
            self.states = states
            self.isRefreshing = false
        }
    }

    /// What Settings shows in a demo picture. No app's settings are read or written.
    func showInDemo(states: [AIApp: AIAppConnection], notes: [AIApp: Note] = [:]) {
        guard DemoMode.isOn else { return }
        self.states = states
        self.notes = notes
    }

    func connect(_ app: AIApp) {
        change(app) { connector, launch in try await connector.connect(app, launch: launch) }
    }

    func disconnect(_ app: AIApp) {
        change(app) { connector, _ in try await connector.disconnect(app) }
    }

    private func change(_ app: AIApp, _ body: @escaping @Sendable (AIAppConnector, MCPServerLaunch) async throws -> Void) {
        guard !DemoMode.isOn, let launch, !busy.contains(app) else { return }
        busy.insert(app)
        notes[app] = nil
        let connector = connector()
        Task {
            let (state, error) = await Task.detached(priority: .userInitiated) { () -> (AIAppConnection, String?) in
                var failure: String?
                do {
                    try await body(connector, launch)
                } catch {
                    failure = error.localizedDescription
                }
                return (await connector.status(app, launch: launch), failure)
            }.value
            self.busy.remove(app)
            self.states[app] = state
            if let error {
                self.notes[app] = Note(text: error, failed: true)
                self.log.error("\(app.rawValue, privacy: .public): \(error, privacy: .private)")
            } else if state == .connected {
                self.notes[app] = Note(text: app.afterConnecting, failed: false)
                self.log.notice("\(app.rawValue, privacy: .public): connected")
            } else {
                self.log.notice("\(app.rawValue, privacy: .public): disconnected")
            }
        }
    }
}
