import Foundation
import Testing
@testable import KleothCore

/// What `MeetingStore`'s writes do to a meeting's `status.json` (redesign §5.2).
@Suite final class MeetingStoreStatusTests {
    private let base: URL
    private let dir: URL
    private let store: MeetingStore
    private let status = MeetingStatusStore()
    private let at = Date(timeIntervalSince1970: 1_767_607_200)
    private let summary = MeetingSummary(tldr: "Short.")

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-store-status-\(UUID().uuidString)", isDirectory: true)
        dir = base.appendingPathComponent("meeting-2026-01-05-090000", isDirectory: true)
        store = MeetingStore(baseDir: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private func url(_ name: String) -> URL { dir.appendingPathComponent(name) }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    private func raw(_ word: String = "Words") -> ScribeResponse {
        ScribeResponse(
            transcripts: [ScribeChannelTranscript(words: [ScribeWord(text: word, start: 0, end: 1, type: "word")], channelIndex: 0)],
            audioDurationSecs: 60, languageCode: "en")
    }

    private func save(raw: ScribeResponse?, summary: MeetingSummary?, tier: String = TranscriptTier.sotaScribe,
                      summaryIsNew: Bool = true) throws {
        let transcript = TranscriptNormalizer.normalize(raw ?? self.raw())
        let metadata = MeetingMetadata(title: "Weekly Sync", date: "2026-01-05", participants: ["Anna"], transcriptTier: tier)
        try store.save(
            in: dir, raw: raw, transcript: transcript, summary: summary,
            summaryMarkdown: summary.map {
                MarkdownRenderer.render(summary: $0, transcript: transcript, metadata: metadata, includeTranscript: true)
            },
            speakerMap: nil, metadata: metadata, summaryIsNew: summaryIsNew)
    }

    private func modified(_ name: String) throws -> Date {
        try #require(FileManager.default.attributesOfItem(atPath: url(name).path)[.modificationDate] as? Date)
    }

    /// An hour before the failure, as after a run that worked.
    private func age() throws {
        for name in ["transcript.json", "summary.json"] where exists(name) {
            try FileManager.default.setAttributes([.modificationDate: at.addingTimeInterval(-3600)], ofItemAtPath: url(name).path)
        }
    }

    /// A transcribed and summarized meeting whose `step` failed later.
    private func meeting(failing step: MeetingFailureStep) throws {
        try save(raw: raw(), summary: summary)
        try age()
        try status.recordFailure(step, message: "No credit left", at: at, in: dir)
        try #require(status.load(in: dir).failure?.step == step)
    }

    @Test func aNewSummaryClearsOnlyASummaryFailure() throws {
        try meeting(failing: .summary)
        try save(raw: nil, summary: summary)
        #expect(!exists(MeetingStatusStore.fileName))
        try meeting(failing: .transcription)
        try save(raw: nil, summary: summary)
        #expect(status.load(in: dir).failure?.step == .transcription)
    }

    @Test func aNewTranscriptClearsAnyFailure() throws {
        for step in MeetingFailureStep.allCases {
            try meeting(failing: step)
            try save(raw: raw(), summary: nil)
            #expect(status.load(in: dir) == MeetingStatus(outdatedSummary: true), "\(step)")
        }
    }

    @Test func onlyASaveRemovesAFailure() throws {
        for step in MeetingFailureStep.allCases {
            try meeting(failing: step)
            let before = status.load(in: dir)
            try store.archiveActiveVariant(in: dir)
            // A summary failure is the version's own: put away with it, back with it.
            #expect(status.load(in: dir) == (step == .summary ? MeetingStatus() : before))
            try store.activateVariant(TranscriptTier.sotaScribe, in: dir)
            #expect(status.load(in: dir) == before)
        }
    }

    @Test func aRenameKeepsTheFailure() throws {
        try meeting(failing: .summary)
        let before = status.load(in: dir)
        let bytes = try Data(contentsOf: url("summary.json"))
        try store.renameMeeting(in: dir, to: "Budget Review")
        #expect(status.load(in: dir) == before)
        #expect(try Data(contentsOf: url("summary.json")) == bytes)
        #expect(try modified("summary.json") == at.addingTimeInterval(-3600))
        #expect(try String(contentsOf: url("summary.md"), encoding: .utf8).contains("Budget Review"))

        // The speakers' names inside the summary: the file is new, the summary is not.
        try save(raw: nil, summary: summary, summaryIsNew: false)
        #expect(try modified("summary.json") > at)
        #expect(status.load(in: dir).failure?.message == "No credit left")
    }

    @Test func switchingTranscriptsKeepsTheFailure() throws {
        try save(raw: raw("Local"), summary: summary, tier: TranscriptTier.local)
        // As an older Kleoth wrote it: another layout, the same content.
        let archived = Data(#"{"tldr":"Short.","action_items":[],"per_speaker_highlights":[]}"#.utf8)
        try archived.write(to: url("summary.json"))
        try age()
        try store.archiveActiveVariant(in: dir)
        try meeting(failing: .transcription)
        let before = status.load(in: dir)

        try store.activateVariant(TranscriptTier.local, in: dir)

        #expect(status.load(in: dir) == before)
        #expect(try Data(contentsOf: url("summary.json")) == archived)
        #expect(try String(contentsOf: url("summary.md"), encoding: .utf8).contains("Short."))
    }

    @Test func relabellingKeepsTheFailure() throws {
        for step in [MeetingFailureStep.audio, .transcription] {
            try meeting(failing: step)
            try store.replaceRawTranscript(in: dir, with: raw())
            #expect(status.load(in: dir).failure?.step == step)
            #expect(try modified("transcript.json") > at)
        }
    }

    @Test func removingTheTranscriptionRemovesAnyFailure() throws {
        for step in MeetingFailureStep.allCases {
            for meta in ["kept", nil, "not json"] {
                try meeting(failing: step)
                try status.recordMissingMicrophone(in: dir)
                if meta == nil { try FileManager.default.removeItem(at: url("meta.json")) }
                if meta == "not json" {
                    try Data("not json".utf8).write(to: url("meta.json"))
                    #expect(throws: (any Error).self) { try store.removeTranscription(in: dir, trash: false) }
                } else {
                    try store.removeTranscription(in: dir, trash: false)
                }
                #expect(status.load(in: dir) == MeetingStatus(microphoneMissing: true))
            }
        }
    }

    @Test func removingTheTranscriptionTakesEveryVersion() throws {
        try save(raw: raw("First"), summary: summary)
        try Data("audio".utf8).write(to: url("mic.m4a"))
        try store.replaceRawTranscript(in: dir, with: raw("First"))
        try store.archiveActiveVariant(in: dir)
        try save(raw: raw("Second"), summary: summary, tier: TranscriptTier.local)
        try #require(exists("variants") && exists(MeetingStore.relabelBackupName))

        try store.removeTranscription(in: dir, trash: false)

        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == [".save.lock", "meta.json", "mic.m4a"])
    }

    // MARK: - A summary from an earlier transcript

    private var outdated: Bool { status.load(in: dir).outdatedSummary }

    /// A new transcript saved over a summary, as a rerun does before (or without) a new one.
    private func rerun() throws {
        try save(raw: raw(), summary: summary)
        try #require(!outdated)
        try save(raw: raw("New words"), summary: nil)
        try #require(outdated)
    }

    @Test func aNewTranscriptMarksTheOldSummary() throws {
        try save(raw: raw(), summary: nil)
        #expect(!exists(MeetingStatusStore.fileName))
        try save(raw: raw("New words"), summary: nil)
        #expect(!outdated)
        try save(raw: nil, summary: summary)
        #expect(!outdated)
        try rerun()
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url("status.json"))) as? [String: Any])
        #expect(object["outdated_summary"] as? Bool == true && object["failure"] == nil)
    }

    @Test func theMarkStaysUntilThereIsANewSummary() throws {
        try rerun()
        try status.recordSummaryStart(at: Date(), in: dir)
        #expect(outdated && status.load(in: dir).failure?.message == "Stopped before the new summary was written.")
        try status.recordFailure(.summary, message: "No credit left", at: at, in: dir)
        try status.dismissFailure(at: at, in: dir)
        #expect(outdated)
        try status.clearFailure(in: dir)
        try store.renameMeeting(in: dir, to: "Budget Review")
        try save(raw: nil, summary: summary, summaryIsNew: false)
        try store.replaceRawTranscript(in: dir, with: raw("New words"))
        #expect(outdated)
        try save(raw: nil, summary: summary)
        #expect(!exists(MeetingStatusStore.fileName))
    }

    /// Newer than its summary, with the same words; a copy has any dates.
    @Test func aRelabelledTranscriptMarksNothing() throws {
        try meeting(failing: .summary)
        try store.replaceRawTranscript(in: dir, with: raw())
        #expect(try modified("transcript.json") > modified("summary.json"))
        #expect(!outdated)
    }

    @Test func aTranscriptThatCannotBeSavedMarksNothing() throws {
        try save(raw: raw(), summary: summary)
        try FileManager.default.removeItem(at: url("transcript.json"))
        try FileManager.default.createDirectory(at: url("transcript.json/x"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try save(raw: raw("New words"), summary: nil) }
        #expect(!outdated)
    }

    /// A failed summary of one version says nothing over the other's summary.
    @Test func aSummaryFailureFollowsItsVersion() throws {
        try save(raw: raw("Local"), summary: summary, tier: TranscriptTier.local)
        try age()
        try store.archiveActiveVariant(in: dir)
        try save(raw: raw(), summary: nil)
        try status.recordFailure(.summary, message: "No credit left", at: at, in: dir)
        try status.dismissFailure(at: at.addingTimeInterval(5), in: dir)
        let failed = status.load(in: dir)

        try store.activateVariant(TranscriptTier.local, in: dir)
        #expect(status.load(in: dir) == MeetingStatus() && exists("summary.json"))
        // Its own failure of a later try, on top of its summary.
        try status.recordFailure(.summary, message: "Busy", notSent: true, at: at, in: dir)

        try store.activateVariant(TranscriptTier.sotaScribe, in: dir)
        #expect(status.load(in: dir) == failed && !exists("summary.json"))
        try store.activateVariant(TranscriptTier.local, in: dir)
        #expect(status.load(in: dir).failure?.message == "Busy" && status.load(in: dir).failure?.notSent == true)
        // What failed for the whole meeting stays, whichever version is shown.
        try status.recordFailure(.transcription, message: "Offline", at: Date(), in: dir)
        try store.activateVariant(TranscriptTier.sotaScribe, in: dir)
        #expect(status.load(in: dir).failure?.message == "Offline")
    }

    /// The mark belongs to the transcript and summary it was set on.
    @Test func theMarkFollowsItsVersion() throws {
        try save(raw: raw("Local"), summary: summary, tier: TranscriptTier.local)
        try store.archiveActiveVariant(in: dir)
        try rerun()

        try store.activateVariant(TranscriptTier.local, in: dir)
        #expect(!outdated && exists("summary.json"))
        try store.activateVariant(TranscriptTier.sotaScribe, in: dir)
        #expect(outdated)

        try store.removeTranscription(in: dir, trash: false)
        #expect(!exists(MeetingStatusStore.fileName))
    }

    /// A crash or a full disk while a version is put away: what the files don't
    /// say about it is on disk before they move.
    @Test func aVersionIsDescribedBeforeItsFilesMove() throws {
        try rerun()
        var metadata = try store.loadMetadata(in: dir)
        metadata.model = "m"
        try MeetingStore.makeEncoder().encode(metadata).write(to: url("meta.json"))
        try FileManager.default.createDirectory(at: url("variants"), withIntermediateDirectories: true)
        // Nothing can leave the folder.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        #expect(throws: (any Error).self) { try store.archiveActiveVariant(in: dir) }

        try #require(exists("transcript.json"))
        let info = try TranscriptVariantInfo(contentsOf: url("variants/\(TranscriptTier.sotaScribe)/variant.json"))
        #expect(info.outdatedSummary == true && info.model == "m")
    }

    /// A later Kleoth's failure is dropped alone, not with everything else.
    @Test func aVersionSurvivesAFailureItCannotRead() throws {
        for failure in [#"{"at": "2026-01-05T10:00:00Z", "step": "translation", "message": "New"}"#, #""new""#] {
            try Data(#"{"transcript_tier": "sota-scribe", "model": "m", "outdated_summary": true, "summary_failure": \#(failure)}"#.utf8)
                .write(to: url("variant.json"))
            let info = try TranscriptVariantInfo(contentsOf: url("variant.json"))
            #expect(info.model == "m" && info.outdatedSummary == true && info.summaryFailure == nil)
        }
    }

    /// `kleoth rename`, or another Mac, while the model writes; what the request
    /// carried (`Ines`, the placeholder title) is in its answer.
    @Test func aSummaryKeepsTheTitleAndNamesGivenMeanwhile() throws {
        try save(raw: raw(), summary: nil)
        let before = SpeakerMap(names: ["speaker_0": "Ines"])
        try MeetingStore.makeEncoder().encode(before).write(to: url("speakers.json"))
        let asked = try store.loadTranscript(in: dir)
        var metadata = try store.loadMetadata(in: dir)
        metadata.title = "Recording · Zoom · Jan 5, 09:00"
        metadata.model = "m"
        let answer = MeetingSummary(title: "Lens talk", tldr: "Short.", actionItems: [ActionItem(owner: "Ines", task: "Send the notice")])

        // Nothing given: the names stay, the placeholder title goes.
        try MeetingStore.makeEncoder().encode(metadata).write(to: url("meta.json"))
        var saved = try store.saveSummary(answer, transcript: asked, askedWith: before, metadata: metadata, in: dir)
        #expect(saved.metadata.title == "Lens talk" && saved.summary.actionItems.map(\.owner) == ["Ines"])

        try store.renameMeeting(in: dir, to: "Budget Review")
        try MeetingStore.makeEncoder().encode(SpeakerMap(names: ["speaker_0": "Wren"])).write(to: url("speakers.json"))
        saved = try store.saveSummary(answer, transcript: asked, askedWith: before, metadata: metadata, in: dir)

        #expect(saved.metadata.title == "Budget Review" && saved.metadata.model == "m")
        #expect(try store.loadMetadata(in: dir).title == "Budget Review")
        #expect(try store.loadSummary(in: dir)?.actionItems.map(\.owner) == ["Wren"])
        for file in ["transcript.md", "summary.md"] {
            let text = try String(contentsOf: url(file), encoding: .utf8)
            #expect(text.contains("Wren") && !text.contains("Ines"), "\(file)")
        }
    }

    @Test func savingATranscriptKeepsTheMissingMicrophone() throws {
        try status.recordMissingMicrophone(in: dir)
        try save(raw: raw(), summary: summary)
        #expect(status.load(in: dir).microphoneMissing)
    }

    @Test func aSaveMakesNoStatusFile() throws {
        try save(raw: raw(), summary: summary)
        try save(raw: nil, summary: summary)
        try save(raw: nil, summary: summary, summaryIsNew: false)
        #expect(!exists(MeetingStatusStore.fileName))
        #expect(!exists(MeetingStatusStore.lockName))
    }
}
