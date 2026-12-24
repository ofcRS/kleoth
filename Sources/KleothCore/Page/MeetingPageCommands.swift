import Foundation

public enum MeetingPageCommand: String, CaseIterable, Sendable {
    case renameSpeakers, writeSummary, transcribeOnDevice, transcribeInCloud, showInFinder, removeTranscription, moveToTrash
}

/// Which commands a meeting's page has now, and which are on. One that makes no
/// sense for the meeting isn't there; one that can't run now is off.
public struct MeetingPageCommands: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var command: MeetingPageCommand
        public var title: String
        public var isEnabled: Bool
    }

    /// A file of the meeting. `unread`: not loaded yet; `empty`: no words in it.
    public enum Part: Sendable {
        case missing, unread, unreadable, empty, readable

        /// Nil: not read yet.
        public init(transcript: MeetingPageContent.Part<Transcript>?) {
            switch transcript {
            case nil: self = .unread
            case .missing?: self = .missing
            case .unreadable?: self = .unreadable
            case .value(let transcript)?:
                self = transcript.utterances.contains { !$0.text.allSatisfy(\.isWhitespace) } ? .readable : .empty
            }
        }

        public init(summary: MeetingPageContent.Part<MeetingSummary>) {
            switch summary {
            case .missing: self = .missing
            case .unreadable: self = .unreadable
            case .value: self = .readable
            }
        }
    }

    /// In the menu's order.
    public var items: [Item]

    /// `versions`: the saved transcript versions; `hasSound`: also sound that a
    /// crash left unfinished; `canSummarize`: an AI is there.
    public init(state: MeetingState, transcript: Part, summary: Part, versions: [String], hasSound: Bool, hasCloudKey: Bool,
                canSummarize: Bool) {
        let isBusy = state.isWorking || state == .recording
        var items: [Item] = []
        func add(_ command: MeetingPageCommand, _ title: String, if isPossible: Bool = true) {
            items.append(Item(command: command, title: title, isEnabled: isPossible && (!isBusy || command == .showInFinder)))
        }
        if transcript != .missing {
            // Names are written into both files, so both must be readable.
            add(.renameSpeakers, "Rename Speakers…", if: transcript == .readable && summary != .unreadable)
            add(.writeSummary, summary == .missing ? "Write the Summary" : "Write the Summary Again",
                if: canSummarize && transcript != .unreadable && transcript != .empty)
        }
        if hasSound {
            if !versions.contains(where: { !TranscriptTier.isSOTA($0) }) { add(.transcribeOnDevice, "Transcribe On-device") }
            if !versions.contains(where: { TranscriptTier.isSOTA($0) }) {
                add(.transcribeInCloud, "Fully Transcribe in the Cloud", if: hasCloudKey)
            }
        }
        add(.showInFinder, "Show in Finder")
        if transcript != .missing { add(.removeTranscription, "Remove Transcription…") }
        add(.moveToTrash, "Move to Trash")
        self.items = items
    }
}
