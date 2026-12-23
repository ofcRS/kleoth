import Foundation

/// Settings → Overview (design `docs/plans/2026-12-08-connect-ai.md` §6):
/// what Kleoth will do, one plain line per feature — Ready, Off or Needs X —
/// with where its control is. Pure: the app gathers the facts, this decides
/// the words.
public enum SetupOverview {
    /// The control a row's button goes to.
    public enum Target: Sendable, Hashable {
        case transcription
        case cloudTranscription
        case summaries
        case afterMeeting(AfterMeetingAction)
        case liveCheck
        case aiApps
    }

    public enum Group: String, Sendable, CaseIterable {
        case meetings = "Meetings"
        case afterMeeting = "After a meeting"
        case aiApps = "AI apps"
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var target: Target
        public var group: Group
        public var title: String
        /// What the feature does, in one line.
        public var description: String
        /// Off, ready, or what it needs; nil while still being looked up.
        public var state: FeatureReadiness?
        /// A word more ("With Claude Code", "Add an ElevenLabs key to use it").
        public var detail: String?

        public var id: String {
            switch target {
            case .afterMeeting(let action): "afterMeeting.\(action.rawValue)"
            default: "\(target)"
            }
        }
    }

    /// What the rows are decided from.
    public struct Facts: Sendable {
        public var onDeviceModelDownloaded: Bool
        /// Finished recordings are transcribed without asking.
        public var autoTranscribe: Bool
        public var hasElevenLabsKey: Bool
        /// The summary provider's name, or why there is none; nil while detection runs.
        public var summaries: Result<String, ProviderError>?
        public var afterMeeting: AfterMeetingSetup
        public var liveCheck: FeatureReadiness
        public var connectedApps: [AIApp]

        public init(onDeviceModelDownloaded: Bool, autoTranscribe: Bool, hasElevenLabsKey: Bool,
                    summaries: Result<String, ProviderError>?, afterMeeting: AfterMeetingSetup,
                    liveCheck: FeatureReadiness, connectedApps: [AIApp]) {
            self.onDeviceModelDownloaded = onDeviceModelDownloaded
            self.autoTranscribe = autoTranscribe
            self.hasElevenLabsKey = hasElevenLabsKey
            self.summaries = summaries
            self.afterMeeting = afterMeeting
            self.liveCheck = liveCheck
            self.connectedApps = connectedApps
        }
    }

    public static func rows(_ facts: Facts) -> [Row] {
        var rows: [Row] = [
            Row(target: .transcription, group: .meetings, title: "Transcription",
                description: facts.autoTranscribe
                    ? "Turns each meeting you record into text, on this Mac."
                    : "Turns a meeting into text on this Mac, when you ask.",
                state: facts.onDeviceModelDownloaded ? .ready : .needs("Not downloaded yet"),
                detail: facts.onDeviceModelDownloaded ? "On this Mac" : nil),
            Row(target: .cloudTranscription, group: .meetings, title: "Cloud transcription",
                description: "Fully transcribe: ElevenLabs Scribe for the best transcript, when you ask.",
                state: facts.hasElevenLabsKey ? .ready : .off,
                detail: facts.hasElevenLabsKey ? nil : "Add an ElevenLabs key to use it"),
            summariesRow(facts.summaries),
            Row(target: .liveCheck, group: .meetings, title: "Check that",
                description: "Ask your T3 Code agent about the last minutes of a meeting, with a shortcut.",
                state: facts.liveCheck, detail: nil),
        ]
        for action in AfterMeetingAction.runOrder {
            rows.append(Row(target: .afterMeeting(action), group: .afterMeeting, title: action.title,
                            description: description(action), state: facts.afterMeeting.readiness(action), detail: nil))
        }
        let connected = facts.connectedApps.map(\.title)
        rows.append(Row(target: .aiApps, group: .aiApps, title: "AI apps",
                        description: "Lets Claude, Cursor or Codex search and read your meetings.",
                        state: connected.isEmpty ? .off : .ready,
                        detail: connected.isEmpty ? "Not connected" : connected.joined(separator: ", ")))
        return rows
    }

    private static func summariesRow(_ result: Result<String, ProviderError>?) -> Row {
        var row = Row(target: .summaries, group: .meetings, title: "Summaries",
                      description: "Writes each meeting's TL;DR, overview and tasks.", state: nil, detail: nil)
        switch result {
        case .success(let name)?:
            row.state = .ready
            row.detail = "With \(name)"
        case .failure(let error)?:
            // Its button goes there, so without the way to it.
            row.state = .needs(error == .noProvider ? SettingsText.noAISetUp : error.localizedDescription)
        case nil:
            row.detail = "Looking for an AI provider…"
        }
        return row
    }

    /// What an after-meeting action does, in one line.
    public static func description(_ action: AfterMeetingAction) -> String {
        switch action {
        case .notes: "Writes a Markdown note of each meeting into a folder you pick (Obsidian or any notes folder)."
        case .reminders: "Adds your tasks to Reminders."
        case .webhook: "Posts each meeting as JSON to a URL you give."
        case .agent: "Sends each meeting to your T3 Code agent over Check that's SSH connection."
        case .prompt: "Runs your own prompt on each meeting with your AI provider and keeps the answer with it."
        case .command: "Runs your own program on each meeting's folder."
        }
    }
}
