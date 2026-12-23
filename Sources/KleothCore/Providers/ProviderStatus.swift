import Foundation

/// What Settings, the popover and onboarding show about the providers: the
/// snapshot plus the resolution for each task. Built by `AppConfig` /
/// `ProviderBootstrap`, displayed as `footerText`.
public struct ProviderStatus: Sendable, Equatable {
    public let snapshot: ProviderSnapshot
    public let summary: Result<ProviderFactory.Selection, ProviderError>
    public let dictation: Result<ProviderFactory.Selection, ProviderError>

    public init(snapshot: ProviderSnapshot,
                summary: Result<ProviderFactory.Selection, ProviderError>,
                dictation: Result<ProviderFactory.Selection, ProviderError>) {
        self.snapshot = snapshot
        self.summary = summary
        self.dictation = dictation
    }

    /// "Summaries via Claude Code (Apple on-device cannot summarize) · Dictation via Apple on-device"
    public var footerText: String {
        [Self.line("Summaries", summary, cannot: "summarize"),
         Self.line("Dictation", dictation, cannot: "clean up dictations")].joined(separator: " · ")
    }

    /// Display names of every available provider, in auto order (onboarding caption).
    public var detectedNames: [String] {
        AIProvider.autoOrder.filter { snapshot[$0]?.isAvailable ?? false }.map(\.displayName)
    }

    private static func line(_ task: String, _ result: Result<ProviderFactory.Selection, ProviderError>, cannot verb: String) -> String {
        switch result {
        case let .success(selection):
            var text = "\(task) via \(selection.provider.displayName)"
            if let from = selection.fellThroughFrom { text += " (\(from.displayName) cannot \(verb))" }
            return text
        case let .failure(error):
            return "\(task): \(error.localizedDescription)"
        }
    }
}

/// Settings' model row for a task: the AI in use and its model, or what keeps
/// that AI from working. Never another AI's models.
public enum AIModelRow: Sendable, Equatable {
    /// The AIs are still looked up.
    case checking
    case model(AIProvider)
    /// The AI and its state, as Accounts shows it ("Not signed in").
    case notUsable(AIProvider, String)
    case notSetUp

    public init(_ status: ProviderStatus?, pick: AIProvider?, for task: AIProvider.Task) {
        guard let status else { self = .checking; return }
        switch ProviderResolver.resolve(task: task, pick: pick, snapshot: status.snapshot) {
        case .none:
            self = .notSetUp
        case let .unavailable(provider, reason):
            self = .notUsable(provider, reason)
        case let .provider(provider, _):
            // Available, and yet no selection: a local server without a model.
            if case .success = task == .summary ? status.summary : status.dictation {
                self = .model(provider)
            } else {
                self = .notUsable(provider, "No models")
            }
        }
    }
}
