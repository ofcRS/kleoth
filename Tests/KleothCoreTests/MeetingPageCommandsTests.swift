import Foundation
import Testing
@testable import KleothCore

/// Which commands the page's "…" has, and which are on.
@Suite struct MeetingPageCommandsTests {
    typealias Part = MeetingPageCommands.Part
    private let local = TranscriptTier.local, cloud = TranscriptTier.sotaScribe

    private func commands(_ state: MeetingState = .ready, transcript: Part = .readable, summary: Part = .readable,
                          versions: [String]? = nil, sound: Bool = true, key: Bool = true, ai: Bool = true) -> MeetingPageCommands {
        MeetingPageCommands(state: state, transcript: transcript, summary: summary, versions: versions ?? [local],
                            hasSound: sound, hasCloudKey: key, canSummarize: ai)
    }
    private func on(_ commands: MeetingPageCommands) -> Set<MeetingPageCommand> { Set(commands.items.filter(\.isEnabled).map(\.command)) }
    private func off(_ commands: MeetingPageCommands) -> Set<MeetingPageCommand> { Set(commands.items.filter { !$0.isEnabled }.map(\.command)) }

    @Test func aReadyMeetingHasEverything() {
        let items = commands().items
        #expect(items.map(\.command) == [.renameSpeakers, .writeSummary, .transcribeInCloud, .showInFinder, .removeTranscription, .moveToTrash])
        #expect(items.filter { !$0.isEnabled }.isEmpty)
        #expect(items.map(\.title) == ["Rename Speakers…", "Write the Summary Again", "Fully Transcribe in the Cloud", "Show in Finder",
                                       "Remove Transcription…", "Move to Trash"])
        #expect(commands(versions: [cloud]).items.first { $0.command == .transcribeOnDevice }?.title == "Transcribe On-device")
    }

    @Test(arguments: [MeetingState.waiting, .saving, .transcribing, .summarizing, .recording])
    func aWorkingMeetingCanOnlyBeShown(_ state: MeetingState) {
        #expect(on(commands(state)) == [.showInFinder])
        #expect(on(commands(state, transcript: .missing, summary: .missing, versions: [])) == [.showInFinder])
    }

    @Test(arguments: [MeetingState.failed("No credit left"), .notSent, .noSummary])
    func whatFailedCanBeDoneAgain(_ state: MeetingState) {
        #expect(on(commands(state, summary: .missing)) == [.renameSpeakers, .writeSummary, .transcribeInCloud, .showInFinder, .removeTranscription, .moveToTrash])
    }

    @Test func everyVersionOnce() {
        func transcribes(_ versions: [String]) -> [MeetingPageCommand] {
            commands(versions: versions).items.map(\.command).filter { [.transcribeOnDevice, .transcribeInCloud].contains($0) }
        }
        #expect(transcribes([local, cloud]).isEmpty && transcribes([cloud, local]).isEmpty)
        #expect(transcribes([local]) == [.transcribeInCloud])
        #expect(transcribes([cloud]) == [.transcribeOnDevice])
    }

    @Test func withoutAKeyOrAnAI() {
        #expect(off(commands(key: false)) == [.transcribeInCloud])
        #expect(off(commands(ai: false)) == [.writeSummary])
        #expect(off(commands(.noSummary, summary: .missing, key: false, ai: false)) == [.transcribeInCloud, .writeSummary])
    }

    @Test func summaryTitles() {
        func title(_ summary: Part) -> String? { commands(summary: summary).items.first { $0.command == .writeSummary }?.title }
        #expect(title(.missing) == "Write the Summary")
        #expect(title(.readable) == "Write the Summary Again" && title(.unreadable) == "Write the Summary Again")
        #expect(off(commands(transcript: .unreadable)) == [.writeSummary, .renameSpeakers])
        #expect(on(commands(summary: .unreadable)).contains(.writeSummary))
        #expect(off(commands(transcript: .empty)).contains(.writeSummary) && on(commands(transcript: .unread)).contains(.writeSummary))
    }

    @Test func renamingSpeakers() {
        for transcript in [Part.unread, .empty, .unreadable] { #expect(off(commands(transcript: transcript)).contains(.renameSpeakers), "\(transcript)") }
        #expect(off(commands(summary: .unreadable)).contains(.renameSpeakers))
        #expect(on(commands(summary: .missing)).contains(.renameSpeakers))
    }

    @Test func aMeetingWithoutATranscript() {
        func all(sound: Bool) -> [MeetingPageCommand] {
            commands(.notTranscribed, transcript: .missing, summary: .missing, versions: [], sound: sound).items.map(\.command)
        }
        #expect(all(sound: true) == [.transcribeOnDevice, .transcribeInCloud, .showInFinder, .moveToTrash])
        #expect(all(sound: false) == [.showInFinder, .moveToTrash])
    }

    @Test func whatWasRead() {
        func transcript(_ texts: String...) -> MeetingPageContent.Part<Transcript> {
            .value(Transcript(utterances: texts.map { Utterance(speakerId: "speaker_1", text: $0) }, languageCode: nil, durationSecs: nil))
        }
        #expect(Part(transcript: transcript("", "Good morning.")) == .readable)
        #expect(Part(transcript: transcript()) == .empty && Part(transcript: transcript(" ", "\n")) == .empty)
        #expect(Part(transcript: nil) == .unread && Part(transcript: .missing) == .missing)
        #expect(Part(transcript: .unreadable(savedText: "Good morning.")) == .unreadable)
        let summary = MeetingSummary(tldr: "The lamp is late.", overview: "", actionItems: [], perSpeakerHighlights: [])
        #expect(Part(summary: .value(summary)) == .readable && Part(summary: .missing) == .missing)
        #expect(Part(summary: .unreadable(savedText: nil)) == .unreadable)
    }
}
