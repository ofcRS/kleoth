import Foundation

/// One stored key and its new value. An empty value clears the key.
public struct SettingsChange: Equatable, Sendable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// What a Settings sheet edits: a copy of the stored values, written only by
/// its Save or Turn On. It never holds the feature's switch.
public protocol SettingsDraft: Equatable, Sendable {
    /// The changes to write: only fields that differ from `loaded`, compared
    /// trimmed, and only fields the sheet shows.
    func changes(since loaded: Self) -> [SettingsChange]
    /// Why Save or Turn On is refused: a value that can never work, and an
    /// empty field only when `turningOn`.
    func problem(turningOn: Bool) -> String?
}

/// The connection to the user's agent. Check that and the "Your agent"
/// automation share it (`live_check_*`); each sheet has its own fields besides.
public struct AgentDraft: SettingsDraft {
    public enum Place: Sendable { case checkThat, automation }

    public let place: Place
    public var host: String
    public var project: String
    public var provider: String
    public var model: String
    public var sshOptions: String
    /// `.checkThat` only.
    public var contextFile: String
    public var windowSeconds: Int
    public var cardSeconds: Int
    /// `.automation` only.
    public var thread: String
    public var instructions: String

    public init(_ place: Place, liveCheck: LiveCheckSettings, afterMeeting: AfterMeetingSettings) {
        self.place = place
        host = liveCheck.host
        project = liveCheck.project
        provider = liveCheck.provider
        model = liveCheck.model
        sshOptions = liveCheck.sshOptions
        contextFile = liveCheck.contextFile
        windowSeconds = liveCheck.windowSeconds
        cardSeconds = liveCheck.cardSeconds
        thread = afterMeeting.agentThread
        instructions = afterMeeting.agentInstructions
    }

    public func changes(since loaded: AgentDraft) -> [SettingsChange] {
        changedKeys(from: loaded.shown, to: shown)
    }

    private var shown: [SettingsChange] {
        typealias Live = LiveCheckSettings.Key
        typealias After = AfterMeetingSettings.Key
        let connection: [SettingsChange] = [
            .init(key: Live.host, value: host), .init(key: Live.project, value: project),
            .init(key: Live.provider, value: provider), .init(key: Live.model, value: model),
            .init(key: Live.sshOptions, value: sshOptions),
        ]
        switch place {
        case .checkThat:
            return connection + [
                .init(key: Live.contextFile, value: contextFile),
                .init(key: Live.windowSeconds, value: String(windowSeconds)),
                .init(key: Live.cardSeconds, value: String(cardSeconds)),
            ]
        case .automation:
            return connection + [
                .init(key: After.agentThread, value: thread), .init(key: After.agentInstructions, value: instructions),
            ]
        }
    }

    public func problem(turningOn: Bool) -> String? {
        let host = host.trimmed, project = project.trimmed, provider = provider.trimmed, model = model.trimmed
        let thread = place == .automation ? thread.trimmed : ""
        if turningOn {
            if host.isEmpty { return "Needs an SSH host" }
            if project.isEmpty, thread.isEmpty {
                return place == .automation ? "Needs a T3 project or thread" : "Needs a T3 project"
            }
            // A thread has its own model.
            if thread.isEmpty, provider.isEmpty != model.isEmpty {
                return "Set both the T3 provider and the model, or leave both empty for the project's default."
            }
        }
        do {
            if !host.isEmpty { _ = try LiveCheckValidation.host(host) }
            if !project.isEmpty { _ = try LiveCheckValidation.project(project) }
            if !provider.isEmpty { _ = try LiveCheckValidation.slug(provider, field: "provider") }
            if !model.isEmpty { _ = try LiveCheckValidation.slug(model, field: "model") }
            _ = try LiveCheckValidation.sshOptions(sshOptions.trimmed)
            if !thread.isEmpty { _ = try LiveCheckValidation.threadId(thread) }
        } catch {
            return String(describing: error)
        }
        return nil
    }
}

/// The webhook's URL, secret and whether the transcript goes along.
public struct WebhookDraft: SettingsDraft {
    public var url: String
    /// A credential: never logged.
    public var secret: String
    public var transcript: Bool

    public init(_ settings: AfterMeetingSettings) {
        url = settings.webhookURL
        secret = settings.webhookSecret
        transcript = settings.webhookTranscript
    }

    public func changes(since loaded: WebhookDraft) -> [SettingsChange] {
        changedKeys(from: loaded.shown, to: shown)
    }

    private var shown: [SettingsChange] {
        typealias Key = AfterMeetingSettings.Key
        return [
            .init(key: Key.webhookURL, value: url), .init(key: Key.webhookSecret, value: secret),
            .init(key: Key.webhookTranscript, value: transcript ? "true" : "false"),
        ]
    }

    public func problem(turningOn: Bool) -> String? {
        guard !url.trimmed.isEmpty else { return turningOn ? "Needs a webhook URL" : nil }
        return AfterMeetingWebhook.problem(with: url)
    }
}

/// The command's program and its time limit.
public struct CommandDraft: SettingsDraft {
    public var path: String
    public var timeoutSeconds: Int

    public init(_ settings: AfterMeetingSettings) {
        path = settings.commandPath
        timeoutSeconds = settings.commandTimeoutSeconds
    }

    public func changes(since loaded: CommandDraft) -> [SettingsChange] {
        changedKeys(from: loaded.shown, to: shown)
    }

    private var shown: [SettingsChange] {
        typealias Key = AfterMeetingSettings.Key
        return [
            .init(key: Key.commandPath, value: path),
            .init(key: Key.commandTimeoutSeconds, value: String(timeoutSeconds)),
        ]
    }

    public func problem(turningOn: Bool) -> String? {
        guard !path.trimmed.isEmpty else { return turningOn ? "Needs a program" : nil }
        return AfterMeetingCommand.problem(path: path)
    }
}

/// The prompt run on every meeting, and the name its answer is shown under.
public struct PromptDraft: SettingsDraft {
    public var name: String
    public var text: String

    public init(_ settings: AfterMeetingSettings) {
        name = settings.promptName
        text = settings.promptText
    }

    public func changes(since loaded: PromptDraft) -> [SettingsChange] {
        changedKeys(from: loaded.shown, to: shown)
    }

    private var shown: [SettingsChange] {
        typealias Key = AfterMeetingSettings.Key
        return [.init(key: Key.promptName, value: name), .init(key: Key.promptText, value: text)]
    }

    public func problem(turningOn: Bool) -> String? {
        turningOn && text.trimmed.isEmpty ? "Needs a prompt" : nil
    }
}

/// The entries of `new` whose trimmed value differs from the same key's in
/// `old`, trimmed as they are read back.
private func changedKeys(from old: [SettingsChange], to new: [SettingsChange]) -> [SettingsChange] {
    let known = Dictionary(uniqueKeysWithValues: old.map { ($0.key, $0.value.trimmed) })
    return new.map { SettingsChange(key: $0.key, value: $0.value.trimmed) }.filter { known[$0.key] != $0.value }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
