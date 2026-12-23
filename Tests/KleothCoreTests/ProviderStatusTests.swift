import Testing
@testable import KleothCore

@Suite struct ProviderStatusTests {
    @Test func footerNamesBothTasks() {
        let status = ProviderStatus(
            snapshot: [:],
            summary: .success(.init(provider: .claudeCode, model: "sonnet", fellThroughFrom: .appleOnDevice)),
            dictation: .success(.init(provider: .appleOnDevice, model: "apple-on-device", fellThroughFrom: nil)))
        #expect(status.footerText == "Summaries via Claude Code (Apple on-device cannot summarize) · Dictation via Apple on-device")
    }

    @Test func footerShowsErrors() {
        let status = ProviderStatus(snapshot: [:], summary: .failure(.noProvider), dictation: .failure(.notSignedIn(tool: "Claude Code")))
        #expect(status.footerText == "Summaries: No AI provider available — open Settings → Accounts. · Dictation: Claude Code is not signed in. Open a terminal, run `claude`, and sign in.")
    }

    /// The model row edits the AI in use, and never another one's model.
    @Test func theModelRowIsTheAIsOwn() {
        func row(_ snapshot: ProviderSnapshot, pick: AIProvider?, _ task: AIProvider.Task = .summary) -> AIModelRow {
            let factory = ProviderFactory(settings: ProviderSettings(pick: pick), openRouterKey: nil, transport: MockTransport(outcomes: []),
                                          runner: MockProcessRunner(stdout: ""), locator: ToolLocator(searchDirectories: []), appleClient: nil)
            return AIModelRow(ProviderStatus(snapshot: snapshot, summary: factory.select(task: .summary, snapshot: snapshot),
                                             dictation: factory.select(task: .dictation, snapshot: snapshot)), pick: pick, for: task)
        }
        let cloud = ProviderAvailability.available(detail: "API key set")
        #expect(row([.openRouter: cloud, .codex: .unavailable(reason: "Not signed in")], pick: .codex) == .notUsable(.codex, "Not signed in"))
        #expect(row([.openRouter: .unavailable(reason: "No API key")], pick: .openRouter) == .notUsable(.openRouter, "No API key"))
        #expect(row([.openRouter: cloud], pick: nil) == .model(.openRouter))
        #expect(row([.openRouter: cloud, .codex: .available(detail: "c")], pick: .codex) == .model(.codex))
        // Codex can't clean up dictations: another AI does.
        #expect(row([.openRouter: cloud, .codex: .available(detail: "c")], pick: .codex, .dictation) == .model(.openRouter))
        // A server that runs and lists no models.
        #expect(row([.openRouter: cloud, .localServer: .available(detail: "0 models")], pick: nil) == .notUsable(.localServer, "No models"))
        #expect(row([:], pick: nil) == .notSetUp)
        #expect(AIModelRow(nil, pick: .codex, for: .summary) == .checking)
    }

    @Test func detectedNamesListAvailableProvidersInAutoOrder() {
        let status = ProviderStatus(
            snapshot: [.openRouter: .available(detail: "k"), .claudeCode: .available(detail: "c"), .codex: .unavailable(reason: "x")],
            summary: .failure(.noProvider), dictation: .failure(.noProvider))
        #expect(status.detectedNames == ["Claude Code", "OpenRouter"])
    }
}
