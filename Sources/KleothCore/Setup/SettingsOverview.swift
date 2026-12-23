import Foundation

/// Settings → Overview (design `docs/plans/2026-12-23-redesign.md` §4.9): what
/// happens after each meeting, what the user can start and what macOS allows,
/// a row each with its state and where its control is. Pure: the app gathers
/// the facts, this decides the words.
public enum SettingsOverview {
    public enum Group: String, CaseIterable, Sendable {
        case afterMeeting = "What Kleoth does after each meeting"
        case onRequest = "What you can start"
        case macOS = "What macOS allows"
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var group: Group
        public var title: String
        /// What it does, or what it covers.
        public var line: String?
        /// Off, ready, or what it needs; nil while still being looked up.
        public var state: FeatureReadiness?
        /// A word more beside the state ("When you ask", "2 on").
        public var detail: String?
        public var page: SettingsPage
        /// The section on `page` its button goes to; nil = the page itself.
        public var anchor: SettingsAnchor?
    }

    /// What the rows are decided from.
    public struct Facts: Sendable {
        /// The speech model for transcripts on this Mac.
        public var modelDownloaded: Bool
        /// Finished recordings are transcribed without asking.
        public var autoTranscribe: Bool
        public var hasElevenLabsKey: Bool
        /// The AI that writes summaries, or why there is none; nil while it is looked up.
        public var summaries: Result<AIProvider, ProviderError>?
        /// nil = covers are off.
        public var coverEngine: CoverEngine?
        /// Whether each engine can draw, as Settings → Covers shows it. An
        /// engine that is left out is still looked up.
        public var coverEngines: [CoverEngine: ProviderAvailability]
        public var coversAutomatic: Bool
        public var afterMeeting: AfterMeetingSetup
        public var dictation: FeatureReadiness
        /// The AI that gets a dictation's text, and the local server's address.
        public var dictationAI: AIInUse
        public var localServer: URL
        public var liveCheck: FeatureReadiness
        /// Check that has a context file, which goes to the agent.
        public var hasContextFile: Bool
        public var connectedApps: [AIApp]
        /// A permission that is left out counts as `.unknown`.
        public var permissions: [Permission: Permission.State]

        public init(modelDownloaded: Bool, autoTranscribe: Bool, hasElevenLabsKey: Bool,
                    summaries: Result<AIProvider, ProviderError>?, coverEngine: CoverEngine?,
                    coverEngines: [CoverEngine: ProviderAvailability], coversAutomatic: Bool, afterMeeting: AfterMeetingSetup,
                    dictation: FeatureReadiness, dictationAI: AIInUse, localServer: URL,
                    liveCheck: FeatureReadiness, hasContextFile: Bool, connectedApps: [AIApp],
                    permissions: [Permission: Permission.State]) {
            self.modelDownloaded = modelDownloaded
            self.autoTranscribe = autoTranscribe
            self.hasElevenLabsKey = hasElevenLabsKey
            self.summaries = summaries
            self.coverEngine = coverEngine
            self.coverEngines = coverEngines
            self.coversAutomatic = coversAutomatic
            self.afterMeeting = afterMeeting
            self.dictation = dictation
            self.dictationAI = dictationAI
            self.localServer = localServer
            self.liveCheck = liveCheck
            self.hasContextFile = hasContextFile
            self.connectedApps = connectedApps
            self.permissions = permissions
        }
    }

    public static func rows(_ facts: Facts) -> [Row] {
        [transcript(facts), summary(facts), cover(facts)] + automations(facts)
            + onRequest(facts) + permissions(facts)
    }

    // MARK: - After each meeting

    private static func transcript(_ facts: Facts) -> Row {
        Row(id: "transcript", group: .afterMeeting, title: "Transcript", line: "Written on this Mac.",
            state: facts.modelDownloaded ? .ready : .needs("Not downloaded yet"),
            detail: facts.modelDownloaded && !facts.autoTranscribe ? whenYouAsk : nil,
            page: .meetings, anchor: .transcription)
    }

    private static func summary(_ facts: Facts) -> Row {
        var row = Row(id: "summary", group: .afterMeeting, title: "Summary and tasks", line: nil,
                      state: nil, detail: nil, page: .summaries, anchor: nil)
        if let writer = writer(facts, orWhatIsMissingIn: &row) {
            row.state = .ready
            row.line = "Written by \(name(writer)). The transcript goes to it."
        }
        return row
    }

    /// Ready only with an AI for the scene and an engine that can draw. What
    /// is known to be missing is said before what is still looked up.
    private static func cover(_ facts: Facts) -> Row {
        var row = Row(id: "cover", group: .afterMeeting, title: "Cover", line: SettingsText.coversOff,
                      state: .off, detail: nil, page: .summaries, anchor: .covers)
        guard let engine = facts.coverEngine else { return row }
        // An engine's raw value is its AI's.
        let drawer = AIProvider(rawValue: engine.rawValue).map(name) ?? engine.displayName
        let availability = facts.coverEngines[engine]
        if facts.summaries == nil, case .unavailable(let reason)? = availability {
            return cover(row, lacks: engine, reason)
        }
        guard let writer = writer(facts, orWhatIsMissingIn: &row) else {
            // Why is in the row above.
            if row.state != nil { row.state = .needs(SettingsText.needsAI) }
            return row
        }
        switch availability {
        case .available?:
            row.state = .ready
            row.line = "Drawn by \(drawer), from a scene \(name(writer)) writes."
            row.detail = facts.coversAutomatic ? nil : whenYouAsk
        case .unavailable(let reason)?:
            return cover(row, lacks: engine, reason)
        case nil:
            row.state = nil
            row.detail = "Looking for \(drawer)…"
        }
        return row
    }

    /// `reason` is the engine's line in Settings → Covers. The button goes to
    /// the key, to the server's address, or to the engines: Codex is
    /// installed and signed in outside Kleoth.
    private static func cover(_ row: Row, lacks engine: CoverEngine, _ reason: String) -> Row {
        var row = row
        let anchor: SettingsAnchor
        switch engine {
        case .openRouter: (row.state, anchor) = (.needs("Needs an OpenRouter key"), .keys)
        case .localServer: (row.state, anchor) = (.needs(reason), .provider)
        case .codex: (row.state, anchor) = (.needs("\(engine.displayName): \(reason)"), .covers)
        }
        row.page = anchor.page
        row.anchor = anchor
        return row
    }

    /// The AI that writes summaries and covers' scenes. Without one, `row`
    /// says so and its button goes to where one is set up.
    private static func writer(_ facts: Facts, orWhatIsMissingIn row: inout Row) -> AIProvider? {
        switch facts.summaries {
        case .success(let provider)?:
            return provider
        case .failure(let error)?:
            row.state = .needs(SettingsText.aiProblem(error))
        case nil:
            row.state = nil
            row.detail = "Looking for an AI provider…"
        }
        row.page = .aiAndKeys
        row.anchor = .provider
        return nil
    }

    /// One row for those that run, and one for each that is on but lacks something.
    private static func automations(_ facts: Facts) -> [Row] {
        let setup = facts.afterMeeting
        var hasAI = true    // also while it is looked up
        if case .failure? = facts.summaries { hasAI = false }
        let running = AfterMeetingAction.runOrder.filter { setup.shownReadiness($0, hasAI: hasAI).isReady }
        let named = running.isEmpty ? AfterMeetingAction.runOrder : running
        let all = Row(id: "automations", group: .afterMeeting, title: "Automations", line: list(named.map(\.title)),
                      state: running.isEmpty ? .off : .ready, detail: running.isEmpty ? nil : "\(running.count) on",
                      page: .automations, anchor: nil)
        return [all] + AfterMeetingAction.runOrder.compactMap { action in
            guard case .needs(let what) = setup.shownReadiness(action, hasAI: hasAI) else { return nil }
            // Ready by itself: only the AI is missing.
            let anchor: SettingsAnchor = setup.readiness(action).isReady ? .provider : .automation(action)
            return Row(id: "automation.\(action.rawValue)", group: .afterMeeting, title: action.title, line: nil,
                       state: .needs(what), detail: nil, page: anchor.page, anchor: anchor)
        }
    }

    // MARK: - What you can start

    private static func onRequest(_ facts: Facts) -> [Row] {
        let apps = facts.connectedApps
        return [
            Row(id: "dictation", group: .onRequest, title: "Dictation",
                line: "Hold fn and shift. " + SettingsText.dictationGoes(to: facts.dictationAI, localServer: facts.localServer),
                state: facts.dictation, detail: nil, page: .dictation, anchor: nil),
            Row(id: "liveCheck", group: .onRequest, title: "Check that",
                line: "Asks your agent during a call. ElevenLabs gets the sound, your agent the words\(facts.hasContextFile ? ", the invite and your context file" : " and the invite").",
                state: facts.liveCheck, detail: nil, page: .meetings, anchor: .liveCheck),
            Row(id: "cloudTranscription", group: .onRequest, title: "Cloud transcription",
                line: "Sends a meeting's sound to ElevenLabs, when you ask.",
                state: facts.hasElevenLabsKey ? .ready : .off,
                detail: facts.hasElevenLabsKey ? nil : "Add an ElevenLabs key to use it",
                page: .aiAndKeys, anchor: .keys),
            Row(id: "aiApps", group: .onRequest, title: "Your AI apps", line: nil,
                state: apps.isEmpty ? .off : .ready,
                detail: apps.isEmpty ? "Not connected" : list(apps.map(\.title)),
                page: .aiAndKeys, anchor: .aiApps),
        ]
    }

    // MARK: - What macOS allows

    /// A row for each permission that something turned on needs and doesn't
    /// have; the others together in one row each. One macOS doesn't tell about
    /// is in none: always so for call audio.
    private static func permissions(_ facts: Facts) -> [Row] {
        var missing: [Row] = []
        var allowed: [Permission] = []
        var notAllowed: [Permission] = []
        for permission in Permission.allCases {
            switch facts.permissions[permission] ?? .unknown {
            case .unknown: continue
            case .allowed: allowed.append(permission)
            case .notAsked, .refused:
                guard isNeeded(permission, facts) else { notAllowed.append(permission); continue }
                missing.append(Row(id: "permission.\(permission.rawValue)", group: .macOS, title: permission.title, line: nil,
                                   state: .needs("Not allowed"), detail: nil,
                                   page: .permissions, anchor: .permission(permission)))
            }
        }
        func together(_ id: String, _ title: String, _ permissions: [Permission], _ state: FeatureReadiness) -> [Row] {
            guard !permissions.isEmpty else { return [] }
            return [Row(id: id, group: .macOS, title: title, line: list(permissions.map(\.title)),
                        state: state, detail: nil, page: .permissions, anchor: nil)]
        }
        return missing + together("allowed", "Allowed", allowed, .ready) + together("notAllowed", "Not allowed", notAllowed, .off)
    }

    private static func isNeeded(_ permission: Permission, _ facts: Facts) -> Bool {
        switch permission {
        case .microphone: true
        case .accessibility: facts.dictation != .off
        case .reminders: facts.afterMeeting.settings.isEnabled(.reminders)
        case .callAudio, .screenRecording, .calendar: false
        }
    }

    // MARK: - Words

    private static let whenYouAsk = "When you ask"

    private static func name(_ provider: AIProvider) -> String { AIInUse.named(provider).name ?? provider.displayName }

    private static func list(_ titles: [String]) -> String { titles.joined(separator: ", ") }
}
