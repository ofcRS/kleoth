import AVFoundation
import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// The review round of design §11: a press caught up from the ring (never
/// capped by the window), gaps named for their cause, the gate on the
/// background, what a cancel costs, the cut and the trailing-speech rule on
/// real tail audio, and the preparation's failures and waiters. Invented
/// meetings, speech and threads.
@Suite struct LiveCheckBackgroundTests {
    typealias Remote = LiveCheckSessionTests.ScriptedRemote
    typealias ScriptedScribe = LiveCheckPrepareTests.ScriptedScribe

    private static let startedAt = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 GMT
    private static let title = "Kleoth: Roadmap review 2027-01-15 08:00"
    private static let project = "11111111-2222-3333-4444-555555555555"
    private let meeting = LiveCheckMeeting(title: "Roadmap review", startedAt: startedAt, timeZone: .gmt, attendees: ["Ada Example"])

    private func session(dir: URL? = nil, patience: TimeInterval = LiveCheckPreparation.patienceSeconds) -> LiveCheckSession {
        LiveCheckSession(threadName: "Roadmap review", startedAt: Self.startedAt, timeZone: .gmt, meetingDir: dir, preparationPatience: patience)
    }

    private func press(_ remote: any T3Remote, window: Int = 300, project: String = Self.project) -> LiveCheckSession.Press {
        let settings = LiveCheckSettings(enabled: true, host: "devbox", project: project, windowSeconds: window, backgroundTranscription: true)
        return LiveCheckSession.Press(settings: settings, meeting: meeting, agent: T3Agent(remote: remote, host: "devbox"))
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-background-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Polls until `condition` holds; the 120 s bound is a hang guard only.
    /// These tests snapshot and encode minutes of audio side by side: about
    /// 15 s each on a green CI run, up to 30 s with four test runs at once.
    private func wait(until condition: @escaping () async -> Bool) async {
        let end = Date().addingTimeInterval(120)
        while Date() < end {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if await condition() { return }
        Issue.record("timed out waiting")
    }

    /// Words 0.4 s apart from `start`, one speaker.
    private static func said(_ text: String, at start: Double, _ speaker: LiveCheckSpeaker = .them) -> [LiveCheckWord] {
        text.split(separator: " ").enumerated().map { index, word in
            LiveCheckWord(start: start + Double(index) * 0.4, end: start + Double(index) * 0.4 + 0.3, speaker: speaker, text: String(word))
        }
    }

    private static let meetingWords: [LiveCheckWord] =
        said("Is the import job still failing", at: 10)
        + said("Let me check that", at: 200, .you)
        + said("It failed at three", at: 300)
        + said("What about the backfill?", at: 380)
        + said("The backfill finished at noon", at: 900, .you)
        + said("And the export?", at: 990)

    /// `seconds` of both lanes at 16 kHz into the tail, a second of each in
    /// turn (the lanes sit on host time: one fed long after the other would
    /// be padded with silence): a 220 Hz tone in `mic`/`system`, silence elsewhere.
    /// Each second is made just before it goes in: a lane first fed more than
    /// about 2 s after the tail was made starts with silence, and making all
    /// of it up front took that long on a busy machine (every span moved
    /// 1.85 s with four test runs at once).
    private static func fill(_ tail: LiveTail, seconds: Double, mic: [Range<Double>], system: [Range<Double>], amplitude: Float = 0.3) {
        let rate = LiveCheckAudio.sampleRate
        let total = Int(seconds * rate)
        var offset = 0
        while offset < total {
            let run = min(16_000, total - offset)
            for (target, voiced) in [(tail.mic, mic), (tail.system, system)] {
                var samples = [Float](repeating: 0, count: run)
                for span in voiced {
                    let from = max(offset, Int(span.lowerBound * rate))
                    let to = min(offset + run, Int(span.upperBound * rate))
                    guard from < to else { continue }
                    for index in from..<to { samples[index - offset] = amplitude * sinf(2 * .pi * 220 * Float(index) / Float(rate)) }
                }
                samples.withUnsafeBufferPointer { target.append($0.baseAddress!, count: run) }
            }
            offset += run
        }
    }

    // MARK: - Item 1: a press is bounded by the ring, never the window

    /// The review's case: a 60 s window, the last chunk ending at 290, a
    /// press at 400. The ring (360 s) still holds 290: all of 290–400 is
    /// transcribed, nothing is called a gap, every word goes once.
    @Test func aPressBehindTheBackgroundCatchesUpFromTheRingNotTheWindow() async throws {
        let scribe = ScriptedScribe(Self.meetingWords)
        let tail = LiveTail(seconds: LiveCheckSettings(windowSeconds: 60, backgroundTranscription: true).tailSeconds)
        #expect(tail.seconds == 360)
        let remote = Remote([LiveCheckSessionTests.reply("mcp:t1", "Say: Still failing.")])
        let session = session()
        await session.enableBackgroundText()
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 150)
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 300)
        #expect(await session.heard?.through == 290)

        let outcome = try await session.check(.tail(tail, scribe, now: 400), press: press(remote, window: 60)) { _ in }
        let pressSpan = try #require(scribe.spans.last)
        #expect(pressSpan.keepFrom == 290)
        #expect(pressSpan.start == 288.5)
        #expect(!outcome.message.contains("Not transcribed"))
        #expect(outcome.entry.gapSeconds == nil)
        for phrase in ["Is the import job still failing", "Let me check that", "It failed at three", "What about the backfill?"] {
            #expect(outcome.message.components(separatedBy: phrase).count == 2, "\(phrase) should be there once")
        }
        #expect(await session.heard?.gaps.isEmpty == true)
    }

    /// Switched off mid-meeting: no chunk starts again, a press still
    /// continues the kept text from the ring, and once the ring has let go of
    /// audio nobody transcribed, the gap says the background was off, not
    /// that the transcription failed.
    @Test func backgroundSwitchedOffMidMeetingThenPresses() async throws {
        let scribe = ScriptedScribe(Self.meetingWords)
        let tail = LiveTail(seconds: 360)
        let remote = Remote([LiveCheckSessionTests.reply("mcp:t1", "Say: Ok."), LiveCheckSessionTests.reply("mcp:t1", "Say: Done.")])
        let session = session()
        await session.enableBackgroundText()
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 150)
        await session.stopBackground()
        // Nothing starts after the stop, however late.
        #expect(await session.backgroundStep(tail: tail, transcriber: scribe, now: 400).chunk == nil)
        #expect(scribe.spans.count == 1)
        let through = try #require(await session.heard?.through)

        let first = try await session.check(.tail(tail, scribe, now: 420), press: press(remote, window: 60)) { _ in }
        #expect(scribe.spans.last?.keepFrom == through)
        #expect(!first.message.contains("Not transcribed"))
        #expect(first.message.contains("What about the backfill?"))

        // 600 s later the ring holds only 645–1000: 420–645 was never transcribed.
        let second = try await session.check(.tail(tail, scribe, now: 1_000), press: press(remote, window: 60)) { _ in }
        #expect(scribe.spans.last?.keepFrom == 645)
        #expect(second.message.contains("Not transcribed (background transcription was off or held for longer than Kleoth keeps the audio): 07:00–10:45."))
        #expect(!second.message.contains("the transcription failed"))
        #expect(second.message.contains("The backfill finished at noon"))
        #expect(second.entry.gapSeconds == 225)
    }

    // MARK: - Item 2: the gate

    /// No chunk while no press could happen; once it could, the background
    /// catches up, and what the ring lost meanwhile is a gap "off or held".
    @Test func theGateHoldsTheBackground() async throws {
        let scribe = ScriptedScribe(Self.meetingWords)
        let tail = LiveTail(seconds: 360)
        let open = GateFlag()
        let session = session()
        await session.enableBackgroundText(gate: { open.value })
        let held = await session.backgroundStep(tail: tail, transcriber: scribe, now: 150)
        #expect(held.chunk == nil)
        #expect(held.wait == LiveCheckChunking.tickSeconds)
        #expect(scribe.spans.isEmpty)
        #expect(await session.backgroundStep(tail: tail, transcriber: scribe, now: 500).chunk == nil)
        #expect(scribe.spans.isEmpty)
        open.value = true
        let chunk = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 600).chunk)
        #expect(chunk.newFrom == 245)
        #expect(chunk.gapSeconds == 245)
        #expect(await session.heard?.gaps == [LiveCheckGap(from: 0, to: 245, cause: .off)])
    }

    // MARK: - Item 5: what a cancel costs

    /// Scribe at the file level: records each call, can hold it at a gate,
    /// can say its upload finished, and can throw when cancelled.
    final class GatedScribe: Transcriber, @unchecked Sendable {
        let usdPerHour = 0.22
        private let lock = NSLock()
        private var gate: CheckedContinuation<Void, Never>?
        private var gated: Bool
        private(set) var durations: [Double] = []
        let words: [ScribeWord]
        let reportsUpload: Bool
        let throwsWhenCancelled: Bool

        init(words: [ScribeWord] = [], gated: Bool = false, reportsUpload: Bool = false, throwsWhenCancelled: Bool = false) {
            self.words = words
            self.gated = gated
            self.reportsUpload = reportsUpload
            self.throwsWhenCancelled = throwsWhenCancelled
        }

        var isWaiting: Bool { lock.withLock { gate != nil } }
        var calls: Int { lock.withLock { durations.count } }

        func open() {
            lock.withLock {
                gate?.resume()
                gate = nil
            }
        }

        func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
            let file = try AVAudioFile(forReading: fileURL)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            let wait = lock.withLock { () -> Bool in
                durations.append(duration)
                defer { gated = false }
                return gated
            }
            if reportsUpload { options.onUploadProgress?(1.0) }
            if wait { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
            if throwsWhenCancelled, Task.isCancelled { throw CancellationError() }
            return ScribeResponse(words: words, languageCode: "en")
        }
    }

    /// The app's cancel of a chunk (the stop, or a press taking it over):
    /// Scribe answered after the cancel, so it billed the chunk; the record
    /// keeps the cost. Cancelled before Scribe had the audio: no cost.
    @Test(arguments: [
        (reportsUpload: false, throwsWhenCancelled: false, billed: true),    // the answer came after the cancel
        (reportsUpload: true, throwsWhenCancelled: true, billed: true),      // the upload had finished
        (reportsUpload: false, throwsWhenCancelled: true, billed: false),    // still uploading
    ])
    func aCancelledChunkKeepsWhatScribeBilled(reportsUpload: Bool, throwsWhenCancelled: Bool, billed: Bool) async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tail = LiveTail(seconds: 360)
        Self.fill(tail, seconds: 160, mic: [10..<20], system: [30..<40])
        let scribe = GatedScribe(gated: true, reportsUpload: reportsUpload, throwsWhenCancelled: throwsWhenCancelled)
        let transcriber = LiveTailTranscriber(scribe: scribe, keyterms: [])
        let session = session(dir: dir)
        await session.enableBackgroundText()
        let chunk = Task { await session.backgroundStep(tail: tail, transcriber: transcriber, now: 150) }
        await wait { scribe.isWaiting }
        await session.stopBackground()
        scribe.open()
        let entry = try #require(await chunk.value.chunk)
        #expect(entry.outcome == "cancelled")
        #expect(scribe.calls == 1)
        if billed {
            #expect(abs(entry.audioSeconds - 140) < 0.5)
            #expect(entry.transcriptionCost == LiveCheckRecordStore.cost(audioSeconds: entry.audioSeconds))
            #expect(entry.transcriptionSeconds != nil)
        } else {
            #expect(entry.audioSeconds == 0)
            #expect(entry.transcriptionCost == nil)
        }
        #expect(await session.heard?.words.isEmpty == true)
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.checks.map(\.outcome) == ["cancelled"])
    }

    /// A press closed while it waits for the preparation: recorded as
    /// cancelled, with its transcription's time and cost.
    @Test func aPressClosedWhileWaitingForThePreparationKeepsItsCost() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scribe = ScriptedScribe(Self.meetingWords)
        let tail = LiveTail(seconds: 360)
        let remote = Remote([LiveCheckSessionTests.reply("mcp:p", "Ready.")], gateFirstCall: true)
        let session = session(dir: dir)
        let press = press(remote)
        let preparing = Task { await session.prepare(press: press, now: 20) }
        await wait { remote.isWaiting }
        let stages = StageLog()
        let asking = Task { try await session.check(.tail(tail, scribe, now: 250), press: press) { await stages.add($0) } }
        await wait { await stages.all.contains(.waitingForPreparation) }
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        remote.open()
        _ = await preparing.value
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        let cancelled = try #require(log.checks.first { $0.outcome == "cancelled" })
        #expect(cancelled.kind == "press")
        #expect(cancelled.audioSeconds == 250)
        #expect(cancelled.transcriptionCost == LiveCheckRecordStore.cost(audioSeconds: 250))
        #expect(cancelled.transcriptionSeconds == 0.5)
        #expect(remote.calls.count == 1)
    }

    /// A press whose transcription is cancelled after Scribe had the audio:
    /// the cancelled entry carries what Scribe billed.
    @Test func aPressCancelledAfterScribeHadTheAudioKeepsItsCost() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = session(dir: dir)
        await #expect(throws: CancellationError.self) {
            _ = try await session.check(.tail(LiveTail(seconds: 360), BilledThenCancelled(), now: 200), press: press(Remote([]))) { _ in }
        }
        let entry = try #require(LiveCheckRecordStore(meetingDir: dir).load()?.checks.first)
        #expect(entry.outcome == "cancelled")
        #expect(entry.audioSeconds == 200)
        #expect(entry.transcriptionCost == LiveCheckRecordStore.cost(audioSeconds: 200))
    }

    struct BilledThenCancelled: LiveCheckTranscribing {
        func transcribe(_ snapshot: LiveTailSnapshot, keepFrom: Double) async throws -> LiveTailTranscript {
            throw LiveTailCancelled(billedSeconds: snapshot.duration, seconds: 1.2)
        }
    }

    // MARK: - The cut and the trailing-speech rule on real tail audio

    /// The chunk's cut goes to the pause in the tail's own audio: both lanes
    /// quiet 135–138 s inside the 130–150 s search.
    @Test func theChunkIsCutAtThePauseInTheTail() async throws {
        let tail = LiveTail(seconds: 360)
        Self.fill(tail, seconds: 160, mic: [0..<135, 138..<160], system: [120..<132, 141..<150])
        let scribe = ScriptedScribe(Self.meetingWords)
        let session = session()
        await session.enableBackgroundText()
        let chunk = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 150).chunk)
        #expect(abs(chunk.windowEnd - 136.5) < 0.06)
        let span = try #require(scribe.spans.first)
        #expect(abs(span.end - 136.5) < 0.06)
    }

    /// A press that ends while someone is still talking, the half-heard word
    /// missing from Scribe's answer: the kept text stops in the silence
    /// before that speech, and the next press transcribes from there.
    @Test func speechRunningIntoAPressIsLeftForTheNext() async throws {
        let tail = LiveTail(seconds: 360)
        Self.fill(tail, seconds: 130, mic: [108..<113], system: [100..<103])
        let scribe = GatedScribe(words: [
            ScribeWord(text: "Is", start: 100.2, end: 100.5, type: "word", speakerId: "speaker_1"),
            ScribeWord(text: " ", start: 100.5, end: 100.6, type: "spacing", speakerId: "speaker_1"),
            ScribeWord(text: "it", start: 100.6, end: 100.9, type: "word", speakerId: "speaker_1"),
            ScribeWord(text: " ", start: 100.9, end: 101.0, type: "spacing", speakerId: "speaker_1"),
            ScribeWord(text: "done?", start: 101.0, end: 102.5, type: "word", speakerId: "speaker_1"),
        ])
        let transcriber = LiveTailTranscriber(scribe: scribe, keyterms: [])
        let remote = Remote([LiveCheckSessionTests.reply("mcp:t1", "Say: Yes."), LiveCheckSessionTests.reply("mcp:t1", "Say: Fine.")])
        let session = session()
        await session.enableBackgroundText()
        let first = try await session.check(.tail(tail, transcriber, now: 110), press: press(remote)) { _ in }
        #expect(first.message.contains("Them: Is it done?"))
        // The mic's speech from 108 s runs into the press: the text stops
        // halfway through the silence before it.
        let through = try #require(await session.heard?.through)
        #expect(abs(through - (102.5 + 108) / 2) < 0.06)
        _ = try await session.check(.tail(tail, transcriber, now: 120), press: press(remote)) { _ in }
        #expect(scribe.durations.count == 2)
        // The second press's audio starts 1.5 s before where the text stopped.
        #expect(abs(scribe.durations[1] - (120 - (through - 1.5))) < 0.1)
    }

    // MARK: - Item 10: words after the press's end

    /// The tail's clock stepped back (a lane stalled) behind text a chunk
    /// already holds: the press sends only words that start before its end,
    /// and the next press sends the rest, once.
    @Test func wordsAfterThePressEndGoWithTheNextPressOnce() async throws {
        let words = Self.said("Is the import job still failing", at: 10) + Self.said("Late words here", at: 284)
        let scribe = ScriptedScribe(words)
        let tail = LiveTail(seconds: 360)
        let remote = Remote([LiveCheckSessionTests.reply("mcp:t1", "Say: Ok."), LiveCheckSessionTests.reply("mcp:t1", "Say: Fine.")])
        let session = session()
        await session.enableBackgroundText()
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 150)
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 300)
        #expect(await session.heard?.through == 290)
        let early = try await session.check(.tail(tail, scribe, now: 282), press: press(remote)) { _ in }
        #expect(early.message.contains("Is the import job still failing"))
        #expect(!early.message.contains("Late words here"))
        let next = try await session.check(.tail(tail, scribe, now: 320), press: press(remote)) { _ in }
        #expect(next.message.components(separatedBy: "Late words here").count == 2)
        #expect(!next.message.contains("Is the import job"))
    }

    // MARK: - Items 7 and 8: the preparation's failures and waiters

    /// A T3 that answers by operation: a start under the meeting's first
    /// title, a start under any other, a lookup; each can be held at its
    /// own gate.
    final class ByOperationRemote: T3Remote, @unchecked Sendable {
        struct Answer {
            var result: Result<ProcessResult, Error>
            var gated = false
        }
        private let lock = NSLock()
        private var gates: [String: CheckedContinuation<Void, Never>] = [:]
        private var _calls: [T3Operation] = []
        let firstStart: Answer
        let laterStart: Answer
        let list: Answer

        init(firstStart: Answer, laterStart: Answer, list: Answer) {
            self.firstStart = firstStart
            self.laterStart = laterStart
            self.list = list
        }

        var calls: [T3Operation] { lock.withLock { _calls } }
        func isWaiting(_ kind: String) -> Bool { lock.withLock { gates[kind] != nil } }
        func open(_ kind: String) { lock.withLock { gates.removeValue(forKey: kind)?.resume() } }

        func run(_ operation: T3Operation, message: String?, timeout: TimeInterval) async throws -> ProcessResult {
            lock.withLock { _calls.append(operation) }
            let (kind, answer): (String, Answer)
            switch operation {
            case let .start(_, title, _, _) where title == LiveCheckBackgroundTests.title: (kind, answer) = ("first", firstStart)
            case .start: (kind, answer) = ("later", laterStart)
            case .list: (kind, answer) = ("list", list)
            default: (kind, answer) = ("other", Answer(result: .failure(URLError(.badURL))))
            }
            if answer.gated { await withCheckedContinuation { continuation in lock.withLock { gates[kind] = continuation } } }
            return try answer.result.get()
        }

        func warm(timeout: TimeInterval) async {}
    }

    /// A preparation past its deadline: a press waiting for it goes at once
    /// (under the next title), not after the 15 s lookup for the run's
    /// thread, which is listed when found.
    @Test func aTimedOutPreparationReleasesAWaitingPressBeforeItsLookup() async throws {
        let remote = ByOperationRemote(
            firstStart: .init(result: .failure(ProviderError.timedOut), gated: true),
            laterStart: .init(result: LiveCheckSessionTests.reply("mcp:own", "Say: Mine.")),
            list: .init(result: LiveCheckSessionTests.list([("mcp:p", Self.title, "2027-01-15T08:00:30Z")]), gated: true)
        )
        let session = session()
        let press = press(remote)
        let preparing = Task { await session.prepare(press: press, now: 20) }
        await wait { remote.isWaiting("first") }
        let stages = StageLog()
        let lines = [LiveCheckLine(start: 10, speaker: .them, text: "Is the import job still failing?")]
        let asking = Task { try await session.check(.lines(lines, now: 250), press: press) { await stages.add($0) } }
        await wait { await stages.all.contains(.waitingForPreparation) }
        remote.open("first")
        await wait { remote.isWaiting("list") }
        // The lookup still hangs: the press is through all the same.
        let outcome = try await asking.value
        #expect(outcome.threadId == "mcp:own")
        guard case .start(_, let title, _, _) = remote.calls.first(where: { if case .start(_, let t, _, _) = $0 { return t != Self.title } else { return false } }) else {
            Issue.record("expected the press's own start")
            return
        }
        #expect(title == Self.title + " (2)")
        remote.open("list")
        let entry = try #require(await preparing.value)
        #expect(entry.outcome == "timed_out")
        #expect(entry.threadId == "mcp:p")
        #expect(await session.threads == ["mcp:own", "mcp:p"])
        #expect(await session.nextThreadTitle == Self.title + " (3)")
    }

    /// A failed run that printed no thread id (or a dropped connection) may
    /// still have made its thread: its title is kept, so a press whose own
    /// start is then lost can never adopt the preparation's orphan by title.
    @Test(arguments: [
        ProcessResult(stdout: Data(), stderr: Data("Connection to devbox closed by remote host.".utf8), status: 255),
        ProcessResult(stdout: Data(#"{"status":"failed","error":"Provider error"}"#.utf8), stderr: Data(), status: 1),
        ProcessResult(stdout: Data("not json".utf8), stderr: Data(), status: 0),
    ])
    func aFailedPreparationKeepsItsTitle(_ failure: ProcessResult) async throws {
        let remote = Remote([.success(failure), LiveCheckSessionTests.reply("mcp:own", "Say: Ok.")])
        let session = session()
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.outcome != "answered")
        #expect(entry.threadId == nil)
        #expect(await session.nextThreadTitle == Self.title + " (2)")
        let lines = [LiveCheckLine(start: 10, speaker: .them, text: "Is it done?")]
        _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[1].operation else {
            Issue.record("expected a start: \(remote.calls[1].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
    }

    /// Refused before ssh ran (an invalid value) or no t3 there: no thread
    /// can exist, so the press keeps the meeting's first title.
    @Test func aLocalPreparationFailureKeepsNoTitle() async throws {
        let remote = Remote([
            .success(ProcessResult(stdout: Data(), stderr: Data(), status: 127)),
            LiveCheckSessionTests.reply("mcp:own", "Say: Ok."),
        ])
        let session = session()
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.outcome == "not_installed")
        #expect(await session.nextThreadTitle == Self.title)
        #expect(LiveCheckSession.isLocal(.refused(detail: "too long"), exitStatus: nil))
        #expect(!LiveCheckSession.isLocal(.refused(detail: "no project"), exitStatus: 1))
        #expect(!LiveCheckSession.isLocal(.unreachable(host: "devbox", detail: ""), exitStatus: 255))
    }

    /// Exit 2 from the preparation: the agent waits for the user in that
    /// thread. It is listed, never written into; the press starts its own.
    @Test func aPreparationWaitingForTheUserIsLeftAlone() async throws {
        let waiting = #"{"threadId":"mcp:w","status":"waiting","reply":"Which project do you mean?","error":null}"#
        let remote = Remote([
            .success(ProcessResult(stdout: Data(waiting.utf8), stderr: Data(), status: 2)),
            LiveCheckSessionTests.reply("mcp:own", "Say: Ok."),
        ])
        let session = session()
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.outcome == "waiting")
        #expect(entry.threadId == "mcp:w")
        #expect(entry.answer == "Which project do you mean?")
        #expect(await session.threadId == nil)
        let lines = [LiveCheckLine(start: 10, speaker: .them, text: "Is it done?")]
        let outcome = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[1].operation else {
            Issue.record("expected a start: \(remote.calls[1].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
        #expect(outcome.threadId == "mcp:own")
        #expect(await session.threads == ["mcp:w", "mcp:own"])
    }

    /// Other connection settings while the preparation runs: the press does
    /// not wait for it and starts its own thread; the preparation's is
    /// listed when it ends, never used.
    @Test func aConnectionChangeWhileThePreparationRuns() async throws {
        let remote = Remote([LiveCheckSessionTests.reply("mcp:own", "Say: Mine."), LiveCheckSessionTests.reply("mcp:p", "Ready.")], gateFirstCall: true)
        let session = session()
        let preparing = Task { await session.prepare(press: press(remote), now: 20) }
        await wait { remote.isWaiting }
        let stages = StageLog()
        let lines = [LiveCheckLine(start: 10, speaker: .them, text: "Is it done?")]
        let other = press(remote, project: "99999999-2222-3333-4444-555555555555")
        let outcome = try await session.check(.lines(lines, now: 250), press: other) { await stages.add($0) }
        #expect(await stages.all == [.asking])
        #expect(outcome.threadId == "mcp:own")
        guard case .start(let project, let title, _, _) = remote.calls[1].operation else {
            Issue.record("expected a start: \(remote.calls[1].operation)")
            return
        }
        #expect(project == "99999999-2222-3333-4444-555555555555")
        #expect(title == Self.title + " (2)")
        remote.open()
        let entry = try #require(await preparing.value)
        #expect(entry.error == "superseded")
        #expect(await session.threadId == "mcp:own")
        #expect(await session.threads == ["mcp:own", "mcp:p"])
    }

    /// The caller that waited for the preparation went away and the meeting
    /// stopped: the run on the VM is not stopped by either, so it finishes,
    /// records itself, and its thread is the meeting's (a Retry may use it).
    @Test func aPreparationFinishesAfterTheStop() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = Remote([LiveCheckSessionTests.reply("mcp:p", "Read the import threads.")], gateFirstCall: true)
        let session = session(dir: dir)
        let preparing = Task { await session.prepare(press: press(remote), now: 20) }
        await wait { remote.isWaiting }
        preparing.cancel()
        await session.stopBackground()
        remote.open()
        let entry = try #require(await preparing.value)
        #expect(entry.outcome == "answered")
        #expect(await session.preparedThread == "mcp:p")
        #expect(await session.threads == ["mcp:p"])
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.checks.map { $0.kind ?? "" } == ["preparation"])
    }
}

/// A switch the tests flip.
final class GateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
