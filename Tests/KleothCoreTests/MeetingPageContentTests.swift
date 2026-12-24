import Foundation
import Testing
@testable import KleothCore

/// What a meeting's page reads from its folder: every file by itself.
@Suite struct MeetingPageContentTests {
    private let transcriptJSON = """
        {"language_code": "en", "words": [
          {"text": "Good", "start": 4.2, "end": 4.5, "type": "word", "speaker_id": "speaker_1"},
          {"text": " ", "start": 4.5, "end": 4.5, "type": "spacing", "speaker_id": "speaker_1"},
          {"text": "morning.", "start": 4.5, "end": 5.0, "type": "word", "speaker_id": "speaker_1"}
        ]}
        """
    private let summaryJSON = """
        {"tldr": "The lamp is late.", "overview": "The glass comes on Friday.", "action_items": [], "per_speaker_highlights": []}
        """
    private let markdown = """
        # Harbour call

        *2026-12-22* — Participants: Ines

        ## TL;DR
        The lamp is late.

        ## Transcript
        **Ines** [0:04]: Good morning.
        """

    /// A folder with the files named; nil = no file.
    private func meeting(_ files: [String: String?]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-\(UUID().uuidString)/meeting-2026-12-22-150000", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files {
            guard let text else { continue }
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return dir
    }

    @Test func anUnreadableSummaryKeepsTheTranscript() throws {
        let dir = try meeting(["transcript.json": transcriptJSON, "summary.json": "{ broken", "summary.md": markdown])
        let content = MeetingPageContent(from: dir)
        #expect(MeetingPageContent.transcript(in: dir).value?.utterances.map(\.text) == ["Good morning."])
        guard case .unreadable(let text) = content.summary else { Issue.record("\(content.summary)"); return }
        #expect(text == "## TL;DR\nThe lamp is late.")
    }

    @Test func withoutMarkdownThereIsNoSavedText() throws {
        for saved in [nil, "", "# Harbour call\n\n*2026-12-22* — Participants: _None_\n\n## Transcript\n_None_\n"] {
            let dir = try meeting(["summary.json": "[]", "summary.md": saved])
            guard case .unreadable(nil) = MeetingPageContent(from: dir).summary else { Issue.record("\(saved ?? "no file")"); return }
        }
    }

    /// A file somebody wrote in themselves loses nothing but the header and the transcript.
    @Test func savedTextWithoutHeadingsStays() throws {
        let dir = try meeting(["summary.json": "{", "summary.md": "My own words.\n\n## Transcripts of the past\nKept."])
        guard case .unreadable(let text) = MeetingPageContent(from: dir).summary else { Issue.record("not unreadable"); return }
        #expect(text == "My own words.\n\n## Transcripts of the past\nKept.")
    }

    @Test func anUnreadableTranscriptKeepsTheSummary() throws {
        let dir = try meeting(["transcript.json": "{ broken", "transcript.md": "Ines: Good morning.\n", "summary.json": summaryJSON])
        let content = MeetingPageContent(from: dir)
        #expect(content.summary.value?.tldr == "The lamp is late.")
        #expect(content.hasTranscriptFile)
        guard case .unreadable(let text) = MeetingPageContent.transcript(in: dir) else { Issue.record("not unreadable"); return }
        #expect(text == "Ines: Good morning.")
    }

    @Test func noFilesIsMissingAndNotUnreadable() throws {
        let dir = try meeting([:])
        let content = MeetingPageContent(from: dir)
        guard case .missing = content.summary, case .missing = MeetingPageContent.transcript(in: dir) else { Issue.record("not missing"); return }
        #expect(content.metadata == nil && content.speakerNames.isEmpty && content.checks.isEmpty && content.versions.isEmpty)
        #expect(!content.hasTranscriptFile && !content.hasUnfinishedSound)
    }

    @Test func aBrokenMetaKeepsTheRest() throws {
        let dir = try meeting(["meta.json": "{", "transcript.json": transcriptJSON, "summary.json": summaryJSON,
                               "speakers.json": #"{"names": {"speaker_1": "Ines"}}"#])
        let content = MeetingPageContent(from: dir)
        #expect(content.metadata == nil)
        #expect(content.summary.value != nil && content.speakerNames == ["speaker_1": "Ines"])
        #expect(MeetingPageContent.transcript(in: dir).value?.utterances.first?.speakerName == "Ines")
    }

    @Test func theShownVersionComesFirst() throws {
        let meta = #"{"title": "Harbour call", "date": "2026-12-22", "participants": [], "consent_acknowledged": true, "transcript_tier": "sota-scribe"}"#
        let dir = try meeting(["meta.json": meta, "transcript.json": transcriptJSON, "variants/local-whisper/transcript.json": transcriptJSON])
        #expect(MeetingPageContent(from: dir).versions == [TranscriptTier.sotaScribe, TranscriptTier.local])
        #expect(MeetingPageContent(from: dir).metadata?.title == "Harbour call")
        // Put away and no transcript shown: it can be restored.
        let away = try meeting(["meta.json": meta, "variants/local-whisper/transcript.json": transcriptJSON])
        #expect(MeetingPageContent(from: away).versions == [TranscriptTier.local])
        #expect(!MeetingPageContent(from: away).hasTranscriptFile)
    }

    /// A marker alone holds no sound, and a kept source is never finished.
    @Test(arguments: [
        (["mic.recording.aac"], true), (["system.recording.aac", ".recording"], true), ([".recording"], false),
        (["mic.recording.damaged.aac", "mic.m4a"], false),
    ])
    func soundLeftByACrashIsFoundByItsName(_ files: [String], _ found: Bool) throws {
        let dir = try meeting(Dictionary(uniqueKeysWithValues: files.map { ($0, "x") }))
        #expect(MeetingPageContent(from: dir).hasUnfinishedSound == found)
    }

    // MARK: - Checked during the call

    private func check(_ kind: String?, _ outcome: String, at end: Double, answer: String?) -> LiveCheckEntry {
        LiveCheckEntry(askedAt: "2026-12-22T15:10:00Z", number: 1, windowStart: 0, windowEnd: end, newFrom: 0, audioSeconds: 1,
                       transcriptionCost: nil, transcriptionSeconds: nil, charactersSent: 1, agentSeconds: nil, exitStatus: 0,
                       outcome: outcome, error: nil, answer: answer, startedThread: false, isRetry: false, kind: kind)
    }

    @Test func checksAreAnsweredPresses() throws {
        let dir = try meeting([:]), store = LiveCheckRecordStore(meetingDir: dir)
        for entry in [
            check(LiveCheckEntry.Kind.preparation, "answered", at: 20, answer: "Read up."),
            check(LiveCheckEntry.Kind.chunk, "answered", at: 150, answer: "x"),
            check(LiveCheckEntry.Kind.press, "answered", at: 900, answer: "The order is from May.\nSay: It was ordered in May."),
            check(nil, "answered", at: 300, answer: "The yard is closed on Monday."),
            check(LiveCheckEntry.Kind.press, "timed_out", at: 500, answer: "Half an answer"),
            check(LiveCheckEntry.Kind.press, "answered", at: 600, answer: " \n"),
            check(LiveCheckEntry.Kind.press, "answered", at: 700, answer: nil),
        ] { try store.append(entry) }
        let checks = MeetingPageContent(from: dir).checks
        #expect(checks.map(\.seconds) == [300, 900])
        #expect(checks.map(\.say) == [nil, "It was ordered in May."])
        #expect(checks.map(\.detail) == ["The yard is closed on Monday.", "The order is from May."])
        #expect(Set(checks.map(\.id)).count == 2)
    }

    @Test func aBrokenCheckFileIsNoChecks() throws {
        let dir = try meeting(["live-help.json": "{", "summary.json": summaryJSON])
        #expect(MeetingPageContent(from: dir).checks.isEmpty && MeetingPageContent(from: dir).summary.value != nil)
    }
}
