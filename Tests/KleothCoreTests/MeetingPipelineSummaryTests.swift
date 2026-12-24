import Testing
import Foundation
@testable import KleothCore

/// What a pipeline run records about its summary
/// (docs/plans/2026-09-24-summary-truncation-and-onboarding-skip.md §3.3, §4.1):
/// `meta.json` names a model and a provider only when that run wrote a summary.
/// Callers stamp both before the run, so without this a meeting whose summary
/// failed would still name the model that produced nothing.
@Suite struct MeetingPipelineSummaryTests {
    // MARK: - Fixtures

    /// An answer with every key the prompt asks for, each with content.
    static let completeAnswer =
        #"{"title":"Audio check before the demo","tldr":"A short hello before the demo.","overview":"","action_items":[],"per_speaker_highlights":[]}"#

    /// The same answer with a placeholder title (2026-11-26).
    static let placeholderTitleAnswer =
        #"{"title":"x","tldr":"A short hello before the demo.","overview":"","action_items":[],"per_speaker_highlights":[]}"#

    /// `x` for every text part (a real case, 2026-11-26).
    static let placeholderAnswer =
        #"{"title":"x","tldr":"x","overview":"x","action_items":[],"per_speaker_highlights":[]}"#

    /// The placeholder title `stop()` gives a meeting.
    static let placeholderTitle = "Recording · Zoom · Nov 26, 10:00"

    /// What one pipeline run left behind.
    struct Outcome {
        let summary: MeetingSummary?
        let summaryError: String?
        /// The saved `meta.json`, read back from disk.
        let meta: MeetingMetadata
        let meetingDir: URL

        func hasFile(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: meetingDir.appendingPathComponent(name).path)
        }
    }

    /// A fresh folder for one test's store and audio; the test removes it.
    static func scratchDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-pipeline-summary-\(UUID().uuidString)", isDirectory: true)
    }

    /// Runs the pipeline on a canned transcript into a store under `baseDir`,
    /// with the metadata stamped the way callers stamp it before a run:
    /// model "m", provider "openrouter".
    static func run(summarizer: Summarizer?, summarize: Bool = true, title: String = "Launch",
                    personalContext: PersonalContextBlock? = nil, meetingDir: URL? = nil,
                    onPhase: (@Sendable (MeetingPipeline.Phase) -> Void)? = nil, in baseDir: URL) async throws -> Outcome {
        let transcriber = CannedTranscriber(response: ScribeResponse(
            words: [ScribeWord(text: "Hello", start: 0, end: 0.5, type: "word", speakerId: "speaker_0")],
            audioDurationSecs: 60
        ))
        let store = MeetingStore(baseDir: baseDir)
        let pipeline = MeetingPipeline(transcriber: transcriber, summarizer: summarizer, store: store)

        // Any bytes do: `AudioProbe` can't read them, so the duration falls
        // back to the transcript's.
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let audioFile = baseDir.appendingPathComponent("audio.m4a")
        try Data("fake-audio".utf8).write(to: audioFile)

        let result = try await pipeline.run(
            audioFile: audioFile,
            metadata: MeetingMetadata(title: title, date: "2026-09-24", model: "m", summaryProvider: "openrouter"),
            options: ScribeOptions(),
            summarize: summarize,
            meetingDir: meetingDir,
            personalContext: personalContext,
            onPhase: onPhase
        )
        return Outcome(
            summary: result.summary,
            summaryError: result.summaryError,
            meta: try store.loadMetadata(in: result.meetingDir),
            meetingDir: result.meetingDir
        )
    }

    // MARK: - Provenance

    @Test func failedSummaryDropsProvenance() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let failing = Summarizer(client: MockChatClient(results: [
            .failure(OpenRouterError.httpError(status: 500, bodySnippet: "x")),
        ]))

        let run = try await Self.run(summarizer: failing, in: baseDir)

        #expect(run.summary == nil)
        #expect(run.summaryError != nil)
        #expect(!run.hasFile("summary.json"))
        #expect(run.hasFile("transcript.json"))  // the transcript is saved as always
        #expect(run.meta.model == nil)
        #expect(run.meta.summaryProvider == nil)
        #expect(run.meta.title == "Launch")  // only the provenance goes
    }

    /// No provider resolved, so the run doesn't summarize. A re-transcription
    /// passes the meeting's saved metadata, provenance of its earlier summary
    /// included — that summary is archived, so the new root must not name it.
    @Test func skippedSummaryDropsProvenance() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(summarizer: nil, summarize: false, in: baseDir)

        #expect(run.summary == nil)
        #expect(run.summaryError == nil)
        #expect(!run.hasFile("summary.json"))
        #expect(run.meta.model == nil)
        #expect(run.meta.summaryProvider == nil)
    }

    /// Lock: a summary keeps the model and provider that wrote it.
    @Test func successfulSummaryKeepsProvenance() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let answering = Summarizer(client: MockChatClient(results: [
            .success(ChatCompletion(content: Self.completeAnswer, finishReason: "stop")),
        ]))

        let run = try await Self.run(summarizer: answering, in: baseDir)

        #expect(run.summary != nil)
        #expect(run.summaryError == nil)
        #expect(run.hasFile("summary.json"))
        #expect(run.meta.model == "m")
        #expect(run.meta.summaryProvider == "openrouter")
    }

    // MARK: - What runs now

    @Test func thePhasesAreReportedInOrder() async throws {
        for (summarizer, expected) in [
            (Self.answering(Self.completeAnswer), [MeetingPipeline.Phase.transcribing, .summarizing]),
            (nil, [.transcribing]),
        ] {
            let baseDir = Self.scratchDir()
            defer { try? FileManager.default.removeItem(at: baseDir) }
            let phases = Phases()
            _ = try await Self.run(summarizer: summarizer, onPhase: { phases.add($0) }, in: baseDir)
            #expect(phases.all == expected)
        }
    }

    // MARK: - The transcript first (2026-12-23)

    /// A quit while the summary is written must not lose a paid transcript.
    @Test func theTranscriptIsSavedBeforeTheSummaryIsAsked() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let status = MeetingStatusStore()
        try status.recordFailure(.transcription, message: "x", at: Date(timeIntervalSince1970: 1_767_607_200), in: dir)
        let client = WatchingClient(answer: Self.completeAnswer) {
            let store = MeetingStore(baseDir: baseDir)
            #expect(try store.loadTranscript(in: dir).utterances.count == 1)
            #expect(try String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8).contains("Hello"))
            #expect(try store.loadSummary(in: dir) == nil)
            // As after a failed summary: no model, the meeting's own title.
            let meta = try store.loadMetadata(in: dir)
            #expect(meta.model == nil && meta.summaryProvider == nil)
            #expect(meta.title == Self.placeholderTitle)
            #expect(meta.cost?.audioDurationSecs == 60 && meta.cost?.summaryUSD == 0)
            #expect(status.load(in: dir).failure == nil)
        }
        let atPhase = Phases()

        let run = try await Self.run(
            summarizer: Summarizer(client: client), title: Self.placeholderTitle, meetingDir: dir,
            onPhase: { phase in
                let saved = FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path)
                if (phase == .summarizing) == saved { atPhase.add(phase) }
            }, in: baseDir
        )

        #expect(client.asked == 1)
        #expect(atPhase.all == [.transcribing, .summarizing])
        #expect(run.hasFile("summary.json") && run.hasFile("summary.md") && run.hasFile("transcript.json"))
        #expect(run.meta.model == "m" && run.meta.summaryProvider == "openrouter")
        #expect(run.meta.title == "Audio check before the demo")
        #expect(run.meta.cost?.summaryUSD == 0.25)
    }

    /// The transcript is safe by then: reported as a transcription failure,
    /// Try Again would pay for it twice.
    @Test func aSummaryThatCannotBeSavedIsASummaryFailure() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
        let client = WatchingClient(answer: Self.completeAnswer) {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("summary.json/x"), withIntermediateDirectories: true)
        }

        let run = try await Self.run(
            summarizer: Summarizer(client: client), title: Self.placeholderTitle, meetingDir: dir, in: baseDir
        )

        #expect(run.summary == nil)
        #expect(run.summaryError?.isEmpty == false)
        #expect(run.hasFile("transcript.json"))
        #expect(run.meta.model == nil && run.meta.title == Self.placeholderTitle)
    }

    /// What the app records as the summary starts, and what a run leaves of it.
    /// On a rerun over the same kind of transcript the old summary is still there.
    @Test func aRunStoppedInTheSummarySaysSo() async throws {
        let status = MeetingStatusStore()
        for (hadSummary, message) in [
            (false, "Stopped before the summary was written."), (true, "Stopped before the new summary was written."),
        ] {
            let baseDir = Self.scratchDir()
            defer { try? FileManager.default.removeItem(at: baseDir) }
            let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let record: @Sendable (MeetingPipeline.Phase) -> Void = { phase in
                if phase == .summarizing { try? status.recordSummaryStart(at: Date(), in: dir) }
            }
            func cutOff() -> WatchingClient {
                WatchingClient(answer: Self.completeAnswer) {
                    let failure = status.load(in: dir).failure
                    #expect(failure?.step == .summary && failure?.message == message)
                }
            }
            if hadSummary { _ = try await Self.run(summarizer: Self.answering(Self.completeAnswer), meetingDir: dir, in: baseDir) }

            // A saved summary leaves nothing of it.
            let client = cutOff()
            _ = try await Self.run(summarizer: Summarizer(client: client), meetingDir: dir, onPhase: record, in: baseDir)
            #expect(client.asked == 1)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("status.json").path))
        }
        // No AI set up: the summary never starts, so nothing is recorded.
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let run = try await Self.run(summarizer: nil, onPhase: { phase in
            if phase == .summarizing { Issue.record("no summary was to be written") }
        }, in: baseDir)
        #expect(!run.hasFile("status.json"))
    }

    /// `kleoth rename`, or another Mac, while the model writes.
    /// Until the new transcript is saved the old one is shown, and a run that fails changes nothing.
    @Test func aRerunThatFailsLeavesTheTranscript() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let first = try await Self.run(summarizer: nil, in: baseDir)
        let dir = first.meetingDir
        let before = try Data(contentsOf: dir.appendingPathComponent("transcript.json"))
        let pipeline = MeetingPipeline(transcriber: FailingTranscriber(), summarizer: nil, store: MeetingStore(baseDir: baseDir))
        await #expect(throws: URLError.self) {
            _ = try await pipeline.run(
                audioFile: baseDir.appendingPathComponent("audio.m4a"),
                metadata: MeetingMetadata(title: "Launch", date: "2026-09-24", transcriptTier: TranscriptTier.sotaScribe),
                options: ScribeOptions(), summarize: false, meetingDir: dir)
        }
        #expect(try Data(contentsOf: dir.appendingPathComponent("transcript.json")) == before)
        #expect(!first.hasFile("variants"))
    }

    /// Found out before the transcriber runs: Cloud is paid.
    @Test func aRunThatCantPutTheTranscriptAwayNeverStarts() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let dir = try await Self.run(summarizer: nil, in: baseDir).meetingDir
        try Data("x".utf8).write(to: dir.appendingPathComponent("variants"))
        await #expect(throws: MeetingStoreError.transcriptNotPutAway(folder: "variants")) {
            try await Self.run(summarizer: nil, meetingDir: dir, in: baseDir)
        }
    }

    /// The first transcription too: into a folder that takes nothing, and into one that isn't made yet.
    @Test func aRunIntoAFolderThatTakesNothingNeverStarts() async throws {
        for (made, lock) in [(true, false), (true, true), (false, false), (false, true)] {
            let baseDir = Self.scratchDir(), fm = FileManager.default
            let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true), closed = made ? dir : baseDir
            try fm.createDirectory(at: closed, withIntermediateDirectories: true)
            let audio = fm.temporaryDirectory.appendingPathComponent("\(baseDir.lastPathComponent).m4a")
            try Data("fake-audio".utf8).write(to: audio)
            try fm.setAttributes(lock ? [.immutable: true] : [.posixPermissions: 0o555], ofItemAtPath: closed.path)
            defer {
                try? fm.setAttributes(lock ? [.immutable: false] : [.posixPermissions: 0o755], ofItemAtPath: closed.path)
                for url in [baseDir, audio] { try? fm.removeItem(at: url) }
            }
            let engine = CountingTranscriber()
            let pipeline = MeetingPipeline(transcriber: engine, summarizer: nil, store: MeetingStore(baseDir: baseDir))
            let name = closed.lastPathComponent
            await #expect(throws: lock ? MeetingStoreError.locked(name) : .transcriptNotPutAway(folder: name), "made: \(made)") {
                _ = try await pipeline.run(
                    audioFile: audio, metadata: MeetingMetadata(title: "Launch", date: "2026-09-24", transcriptTier: TranscriptTier.sotaScribe),
                    options: ScribeOptions(), summarize: false, meetingDir: dir)
            }
            #expect(engine.runs == 0, "made: \(made), locked: \(lock)")
        }
    }

    @Test func aTitleGivenMeanwhileStays() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
        let client = WatchingClient(answer: Self.completeAnswer) {
            try MeetingStore(baseDir: baseDir).renameMeeting(in: dir, to: "Lens delivery")
        }

        let run = try await Self.run(
            summarizer: Summarizer(client: client), title: Self.placeholderTitle, meetingDir: dir, in: baseDir
        )

        #expect(run.meta.title == "Lens delivery")
        #expect(run.meta.model == "m" && run.meta.cost?.summaryUSD == 0.25)
        #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8).contains("Lens delivery"))
    }

    /// The names of the model's request are in its answer; the file has other ones by now.
    @Test func speakerNamesGivenMeanwhileStay() async throws {
        let answer = #"{"title":"","tldr":"A short hello before the demo.","overview":"","#
            + #""action_items":[{"task":"Send the notice","owner":"Ines"}],"per_speaker_highlights":[{"speaker":"Ines","highlights":["Said hello"]}]}"#
        for before in [SpeakerMap(names: ["speaker_0": "Ines"]), nil] {
            let baseDir = Self.scratchDir()
            defer { try? FileManager.default.removeItem(at: baseDir) }
            let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let speakers = dir.appendingPathComponent("speakers.json")
            if let before { try JSONEncoder().encode(before).write(to: speakers) }
            let now = try JSONEncoder().encode(SpeakerMap(names: ["speaker_0": "Wren"]))
            let client = WatchingClient(answer: before == nil ? answer.replacingOccurrences(of: "Ines", with: "speaker_0") : answer) {
                try now.write(to: speakers)
            }

            let run = try await Self.run(summarizer: Summarizer(client: client), meetingDir: dir, in: baseDir)

            #expect(try Data(contentsOf: speakers) == now)
            let saved = try #require(try MeetingStore(baseDir: baseDir).loadSummary(in: dir))
            #expect(run.summary?.actionItems.first?.owner == "Wren")
            #expect(saved.actionItems.map(\.owner) == ["Wren"] && saved.perSpeakerHighlights.map(\.speaker) == ["Wren"])
            for file in ["transcript.md", "summary.md"] {
                let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
                #expect(text.contains("Wren") && !text.contains("Ines"))
            }
        }
    }

    // MARK: - The model's title (2026-11-26)

    static func answering(_ answers: String...) -> Summarizer {
        Summarizer(client: MockChatClient(results: answers.map {
            .success(ChatCompletion(content: $0, finishReason: "stop"))
        }))
    }

    /// The `x` case: placeholders twice, so no summary — and the meeting keeps
    /// its own title.
    @Test func placeholderSummaryIsNotSavedAndKeepsTheTitle() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(
            summarizer: Self.answering(Self.placeholderAnswer, Self.placeholderAnswer),
            title: Self.placeholderTitle, in: baseDir
        )

        #expect(run.summary == nil)
        #expect(run.summaryError == "The summary came back with placeholder text instead of content (title, tldr, overview). Try again, or use another model.")
        #expect(!run.hasFile("summary.json"))
        #expect(run.meta.title == Self.placeholderTitle)
    }

    /// A real summary with a placeholder title: saved, but the title is no
    /// title — the meeting keeps its own, and summary.json has none.
    @Test func placeholderModelTitleIsNotAdopted() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(
            summarizer: Self.answering(Self.placeholderTitleAnswer), title: Self.placeholderTitle, in: baseDir
        )

        #expect(run.summary != nil)
        #expect(run.summary?.title == nil)
        #expect(run.hasFile("summary.json"))
        #expect(run.meta.title == Self.placeholderTitle)
    }

    /// Lock: a real model title still replaces a placeholder one…
    @Test func realModelTitleReplacesAPlaceholder() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(
            summarizer: Self.answering(Self.completeAnswer), title: Self.placeholderTitle, in: baseDir
        )

        #expect(run.meta.title == "Audio check before the demo")
    }

    /// The `x` an earlier run saved as the title is no title: summarizing
    /// again replaces it.
    @Test func savedPlaceholderTitleIsReplaced() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(summarizer: Self.answering(Self.completeAnswer), title: "x", in: baseDir)

        #expect(run.meta.title == "Audio check before the demo")
    }

    /// …and never a calendar event's name or a title the user typed.
    @Test func realMeetingTitleIsKept() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let run = try await Self.run(
            summarizer: Self.answering(Self.completeAnswer), title: "Weekly sync with Acme", in: baseDir
        )

        #expect(run.summary != nil)
        #expect(run.meta.title == "Weekly sync with Acme")
    }

    // MARK: - Personal context (design 2026-12-06 §2.2)

    static let background = PersonalContextBlock(
        text: "BACKGROUND FOR THIS SUMMARY, from Kleoth.",
        sources: [PersonalContextSource(kind: "profile", path: "context/me.md", characters: 12, status: "sent")]
    )

    /// The block rides in the request, and `context.json` says so beside the summary.
    @Test func aSummaryWithABackgroundRecordsIt() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let client = MockChatClient(results: [.success(ChatCompletion(content: Self.completeAnswer, finishReason: "stop"))])

        let run = try await Self.run(summarizer: Summarizer(client: client), personalContext: Self.background, in: baseDir)

        #expect(try #require(client.calls.first).messages[1].content.contains("\n\nBACKGROUND FOR THIS SUMMARY, from Kleoth.\n\nTranscript:\n"))
        let record = try #require(PersonalContextRecord.load(in: run.meetingDir))
        #expect(record.block == Self.background.text)
        #expect(record.summaryProvider == "openrouter")
        #expect(record.model == "m")
    }

    /// A failed summary keeps whatever described the summary before (none here).
    @Test func aFailedSummaryWritesNoRecord() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let failing = Summarizer(client: MockChatClient(results: [.failure(OpenRouterError.httpError(status: 500, bodySnippet: "x"))]))

        let run = try await Self.run(summarizer: failing, personalContext: Self.background, in: baseDir)

        #expect(run.summary == nil)
        #expect(!run.hasFile("context.json"))
    }

    /// A summary written without a block removes an older `context.json`.
    @Test func aSummaryWithoutABackgroundRemovesAStaleRecord() async throws {
        let baseDir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: baseDir) }
        let dir = baseDir.appendingPathComponent("meeting-2026-09-24-100000", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("context.json"))

        let run = try await Self.run(summarizer: Self.answering(Self.completeAnswer), meetingDir: dir, in: baseDir)

        #expect(run.summary != nil)
        #expect(!run.hasFile("context.json"))
    }
}

private final class Phases: @unchecked Sendable {
    private let lock = NSLock()
    private var phases: [MeetingPipeline.Phase] = []
    var all: [MeetingPipeline.Phase] { lock.withLock { phases } }
    func add(_ phase: MeetingPipeline.Phase) { lock.withLock { phases.append(phase) } }
}

/// Answers once `look` has seen the meeting's folder.
private final class WatchingClient: ChatCompleting, @unchecked Sendable {
    private let answer: String
    private let look: @Sendable () throws -> Void
    private(set) var asked = 0

    init(answer: String, look: @escaping @Sendable () throws -> Void) {
        self.answer = answer
        self.look = look
    }

    func complete(
        messages: [ChatMessage], model: String, responseFormat: OpenRouterResponseFormat,
        maxTokens: Int, temperature: Double?, reasoning: OpenRouterReasoning?
    ) async throws -> ChatCompletion {
        asked += 1
        do { try look() } catch { Issue.record(error) }
        return ChatCompletion(content: answer, usage: ChatUsage(promptTokens: 1, completionTokens: 1, cost: 0.25), finishReason: "stop")
    }
}

private struct FailingTranscriber: Transcriber {
    var usdPerHour: Double { 0 }
    func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
        throw URLError(.notConnectedToInternet)
    }
}

/// Returns a canned response instead of transcribing, and bills nothing.
private struct CannedTranscriber: Transcriber {
    let response: ScribeResponse
    var usdPerHour: Double { 0 }
    func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
        response
    }
}

private final class CountingTranscriber: Transcriber, @unchecked Sendable {
    let usdPerHour = 0.22
    private(set) var runs = 0

    func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
        runs += 1
        return ScribeResponse(words: [], audioDurationSecs: 60)
    }
}
