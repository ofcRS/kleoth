import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// The meeting's thread prepared at the start and the meeting transcribed in
/// the background (live-check design §11), against a scripted T3 and a
/// scripted Scribe: which call the first press makes, what a press waits for,
/// what reaches the thread, what `live-help.json` keeps. Invented meetings
/// and speech.
@Suite struct LiveCheckPrepareTests {
    typealias Remote = LiveCheckSessionTests.ScriptedRemote

    /// Scribe over an invented meeting: the words that start in the audio it
    /// is given (from `keepFrom`), a word the audio's end cuts off ending
    /// there, as Scribe hears it.
    final class ScriptedScribe: LiveCheckTranscribing, @unchecked Sendable {
        private let lock = NSLock()
        private let words: [LiveCheckWord]
        private var failures: Int
        private var gated: Bool
        private var gate: CheckedContinuation<Void, Never>?
        private var _spans: [(start: Double, end: Double, keepFrom: Double)] = []

        init(_ words: [LiveCheckWord], failFirst: Int = 0, gateFirstCall: Bool = false) {
            self.words = words
            failures = failFirst
            gated = gateFirstCall
        }

        var spans: [(start: Double, end: Double, keepFrom: Double)] { lock.withLock { _spans } }
        var isWaiting: Bool { lock.withLock { gate != nil } }

        func open() {
            lock.withLock {
                gate?.resume()
                gate = nil
            }
        }

        func transcribe(_ snapshot: LiveTailSnapshot, keepFrom: Double) async throws -> LiveTailTranscript {
            let end = snapshot.start + snapshot.duration
            let (wait, fail) = lock.withLock { () -> (Bool, Bool) in
                _spans.append((snapshot.start, end, keepFrom))
                defer { gated = false }
                if failures > 0 {
                    failures -= 1
                    return (gated, true)
                }
                return (gated, false)
            }
            if wait { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
            if fail { throw URLError(.timedOut) }
            let heard = words.filter { $0.start >= keepFrom && $0.start < end }.map { word in
                var cut = word
                cut.end = min(word.end, end)
                return cut
            }
            return LiveTailTranscript(
                words: heard, billedSeconds: snapshot.duration, seconds: 0.5, calls: heard.isEmpty ? 0 : 1, languageCode: "en",
                committedEnd: LiveCheckChunking.committedEnd(words: heard.map { ($0.start, $0.end) }, audioEnd: end, keepFrom: keepFrom)
            )
        }
    }

    private static let startedAt = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 GMT
    private static let title = "Kleoth: Roadmap review 2027-01-15 08:00"
    private let settings = LiveCheckSettings(enabled: true, host: "devbox", project: "11111111-2222-3333-4444-555555555555")
    private let meeting = LiveCheckMeeting(title: "Roadmap review", startedAt: startedAt, timeZone: .gmt, attendees: ["Ada Example"])

    private func session(dir: URL? = nil, patience: TimeInterval = LiveCheckPreparation.patienceSeconds) -> LiveCheckSession {
        LiveCheckSession(threadName: "Roadmap review", startedAt: Self.startedAt, timeZone: .gmt, meetingDir: dir, preparationPatience: patience)
    }

    private func press(_ remote: Remote) -> LiveCheckSession.Press {
        LiveCheckSession.Press(settings: settings, meeting: meeting, agent: T3Agent(remote: remote, host: "devbox"))
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-prepare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private let lines = [
        LiveCheckLine(start: 10, speaker: .them, text: "Is the import job still failing?"),
        LiveCheckLine(start: 200, speaker: .you, text: "Let me check that."),
    ]

    /// Words 0.4 s apart from `start`, one speaker.
    private static func said(_ text: String, at start: Double, _ speaker: LiveCheckSpeaker = .them) -> [LiveCheckWord] {
        text.split(separator: " ").enumerated().map { index, word in
            LiveCheckWord(start: start + Double(index) * 0.4, end: start + Double(index) * 0.4 + 0.3, speaker: speaker, text: String(word))
        }
    }

    /// An invented meeting: a word runs across the first cut (140 s, the
    /// middle of a silent search window), a question at 7:00.
    private static let meetingWords: [LiveCheckWord] =
        said("Is the import job still failing", at: 10)
        + said("It failed again overnight", at: 138.5)          // "overnight" at 139.7–140.0: cut off at 140
        + said("Let me check that", at: 200, .you)
        + said("The retry landed at noon", at: 330)
        + said("What about the backfill?", at: 420)
        + said("It finished an hour ago", at: 470, .you)

    /// Polls until `condition` holds; the 120 s bound is a hang guard only.
    /// The capture tests encode minutes of audio side by side: about 15 s
    /// each on a green CI run, up to 30 s with four test runs at once.
    private func wait(until condition: @escaping () async -> Bool) async {
        let end = Date().addingTimeInterval(120)
        while Date() < end {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if await condition() { return }
        Issue.record("timed out waiting")
    }

    // MARK: - Preparation

    @Test func aPreparedThreadTakesTheFirstPressAsASend() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remote = Remote([Self.reply("mcp:p", "Read the import job threads."), Self.reply("mcp:p", "Say: Yes, still failing.")])
        let session = session(dir: dir)
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.kind == "preparation")
        #expect(entry.outcome == "answered")
        #expect(entry.threadId == "mcp:p")
        #expect(entry.answer == "Read the import job threads.")
        guard case .start(_, let title, nil, nil) = remote.calls[0].operation else {
            Issue.record("expected a start: \(remote.calls[0].operation)")
            return
        }
        #expect(title == Self.title)
        let preparation = try #require(remote.calls[0].message)
        #expect(preparation.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(preparation.contains("PREPARATION, meeting time 00:20"))
        #expect(preparation.contains("Attendees: Ada Example"))

        let first = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        #expect(remote.calls[1].operation == .send(thread: "mcp:p"))
        let message = try #require(remote.calls[1].message)
        #expect(!message.contains("RULES FOR THIS WHOLE THREAD"))
        #expect(message.contains("CHECK 1, meeting time 04:10"))
        #expect(message.contains("Is the import job still failing?"))
        #expect(first.entry.number == 1)
        #expect(!first.entry.startedThread)
        // The preparation came first: the meeting can't be renamed anymore,
        // and the preparation never runs twice.
        #expect(await session.prepare(press: press(remote), now: 30) == nil)

        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.threads == ["mcp:p"])
        #expect(log.checks.map(\.kind) == ["preparation", "press"])
    }

    /// A failed preparation costs the press nothing: it starts its own
    /// thread with the seed, as without preparation, under the next title.
    @Test func aFailedPreparationLeavesThePressToStartItsOwnThread() async throws {
        let failedRun = #"{"threadId":"mcp:f","status":"failed","reply":null,"error":"Provider error"}"#
        let remote = Remote([
            .success(ProcessResult(stdout: Data(failedRun.utf8), stderr: Data(), status: 1)),
            Self.reply("mcp:own", "Say: Still failing."),
        ])
        let session = session()
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.outcome == "run_failed")
        #expect(entry.threadId == "mcp:f")
        #expect(await session.threadId == nil)

        _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[1].operation else {
            Issue.record("expected the press to start a thread: \(remote.calls[1].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
        #expect(remote.calls[1].message?.contains("RULES FOR THIS WHOLE THREAD") == true)
        #expect(await session.threads == ["mcp:f", "mcp:own"])
    }

    /// A preparation past its deadline whose thread can't be found: the
    /// title is kept for it, and the press never waits on a lookup.
    @Test func aTimedOutPreparationNeverDelaysThePress() async throws {
        let remote = Remote([.failure(ProviderError.timedOut), Self.list([]), Self.reply("mcp:own", "Say: Ok.")])
        let session = session()
        let entry = try #require(await session.prepare(press: press(remote), now: 20))
        #expect(entry.outcome == "timed_out")
        if case .list = remote.calls[1].operation {} else { Issue.record("expected the preparation's own lookup") }

        _ = try await session.check(.lines(lines, now: 250), press: press(remote)) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[2].operation else {
            Issue.record("expected a start straight away: \(remote.calls[2].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
        #expect(remote.calls.count == 3)
    }

    /// A press during the preparation transcribes, says it waits, then
    /// sends to the prepared thread: one thread, the context already read.
    @Test func aPressDuringThePreparationWaitsForItThenSends() async throws {
        let remote = Remote([Self.reply("mcp:p", "Ready."), Self.reply("mcp:p", "Say: Yes.")], gateFirstCall: true)
        let session = session()
        let press = press(remote)
        let preparing = Task { await session.prepare(press: press, now: 20) }
        await wait { remote.isWaiting }
        #expect(await session.isPreparing)
        let stages = StageLog()
        let lines = lines
        let asking = Task { try await session.check(.lines(lines, now: 250), press: press) { await stages.add($0) } }
        await wait { await stages.all.contains(.waitingForPreparation) }
        #expect(remote.calls.count == 1)
        remote.open()
        _ = await preparing.value
        let outcome = try await asking.value
        #expect(await stages.all == [.waitingForPreparation, .asking])
        #expect(remote.calls[1].operation == .send(thread: "mcp:p"))
        #expect(outcome.threadId == "mcp:p")
        #expect(await session.threads == ["mcp:p"])
    }

    /// A preparation that runs past its patience: the press starts its own
    /// thread; the preparation's is listed when it ends, never used.
    @Test func aPressStopsWaitingForASlowPreparation() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // The gated preparation takes its reply last.
        let remote = Remote([Self.reply("mcp:own", "Say: Mine."), Self.reply("mcp:p", "Ready.")], gateFirstCall: true)
        let session = session(dir: dir, patience: 0.2)
        let press = press(remote)
        let preparing = Task { await session.prepare(press: press, now: 20) }
        await wait { remote.isWaiting }
        let outcome = try await session.check(.lines(lines, now: 250), press: press) { _ in }
        guard case .start(_, let title, _, _) = remote.calls[1].operation else {
            Issue.record("expected the press's own start: \(remote.calls[1].operation)")
            return
        }
        #expect(title == Self.title + " (2)")
        #expect(outcome.threadId == "mcp:own")
        remote.open()
        let entry = await preparing.value
        #expect(entry?.error == "superseded")
        #expect(await session.threadId == "mcp:own")
        #expect(await session.threads == ["mcp:own", "mcp:p"])
        // The next thread would be part 3: both titles are taken.
        #expect(await session.nextThreadTitle == Self.title + " (3)")
    }

    @Test func aPressBeforeThePreparationSkipsIt() async throws {
        let remote = Remote([Self.reply("mcp:t1", "Say: Ok.")])
        let session = session()
        _ = try await session.check(.lines(lines, now: 15), press: press(remote)) { _ in }
        #expect(await session.prepare(press: press(remote), now: 20) == nil)
        #expect(remote.calls.count == 1)
    }

    // MARK: - Background transcription

    /// Chunks keep the meeting; the first press transcribes only the rest
    /// and sends everything from 00:00, every word once; the next sends
    /// only what came after.
    @Test func theThreadGetsTheWholeMeetingEveryWordOnce() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scribe = ScriptedScribe(Self.meetingWords)
        let tail = LiveTail(seconds: 400)
        let remote = Remote([Self.reply("mcp:t1", "Say: An hour ago."), Self.reply("mcp:t1", "Say: Fine.")])
        let session = session(dir: dir)
        await session.enableBackgroundText()

        #expect(await session.backgroundStep(tail: tail, transcriber: scribe, now: 100).chunk == nil)
        let first = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 150).chunk)
        #expect(first.kind == "chunk")
        #expect(first.outcome == "transcribed")
        #expect(first.windowEnd == 140)
        // "overnight" was cut off at 140: the text stops before it.
        let through = try #require(first.heardThrough)
        #expect(through > 139.3 && through < 139.7)
        #expect(await session.backgroundStep(tail: tail, transcriber: scribe, now: 200).chunk == nil)
        let second = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 300).chunk)
        #expect(second.newFrom == through)
        #expect(abs(second.windowStart - (through - 1.5)) < 0.01)

        let outcome = try await session.check(.tail(tail, scribe, now: 430), press: press(remote)) { _ in }
        // The press transcribed only from the last chunk's end.
        let pressSpan = try #require(scribe.spans.last)
        #expect(pressSpan.keepFrom == 290)
        #expect(pressSpan.end == 430)
        let message = outcome.message
        #expect(message.contains("What was said in 00:00–07:10:"))
        for phrase in ["Is the import job still failing", "It failed again overnight", "Let me check that", "The retry landed at noon"] {
            #expect(message.components(separatedBy: phrase).count == 2, "\(phrase) should be there once")
        }
        #expect(message.contains(">>> QUESTION | [07:00] Them: What about the backfill?"))
        #expect(outcome.entry.newFrom == 0)
        #expect(outcome.entry.linesSent == 5)

        _ = try await session.check(.tail(tail, scribe, now: 480), press: press(remote)) { _ in }
        let next = try #require(remote.calls[1].message)
        #expect(next.contains("Only what was said since check 1 (07:10–08:00)"))
        #expect(next.contains("It finished an hour ago"))
        #expect(!next.contains("backfill"))

        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.checks.map { $0.kind ?? "" } == ["chunk", "chunk", "press", "press"])
        #expect(log.checks.allSatisfy { $0.transcriptionCost != nil })
    }

    /// A failing Scribe is retried after 30 s, never piled up; the press
    /// covers the span meanwhile.
    @Test func aFailedChunkWaitsBeforeTryingAgain() async throws {
        let scribe = ScriptedScribe(Self.meetingWords, failFirst: 1)
        let tail = LiveTail(seconds: 400)
        let session = session()
        await session.enableBackgroundText()
        let failed = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 150).chunk)
        #expect(failed.outcome == "transcription_failed")
        let waiting = await session.backgroundStep(tail: tail, transcriber: scribe, now: 165)
        #expect(waiting.chunk == nil)
        #expect(waiting.wait == 5)
        #expect(scribe.spans.count == 1)
        let retried = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 181).chunk)
        #expect(retried.outcome == "transcribed")
        #expect(scribe.spans.count == 2)
    }

    /// Scribe down for longer than the ring holds: the lost span is a gap,
    /// and the thread is told.
    @Test func audioTheRingLostIsAGapTheThreadIsToldAbout() async throws {
        let scribe = ScriptedScribe(Self.meetingWords, failFirst: 1)
        let tail = LiveTail(seconds: 200)
        let remote = Remote([Self.reply("mcp:t1", "Say: Ok.")])
        let session = session()
        await session.enableBackgroundText()
        _ = await session.backgroundStep(tail: tail, transcriber: scribe, now: 150)
        let chunk = try #require(await session.backgroundStep(tail: tail, transcriber: scribe, now: 400).chunk)
        #expect(chunk.newFrom == 205)
        #expect(chunk.gapSeconds == 205)
        let outcome = try await session.check(.tail(tail, scribe, now: 430), press: press(remote)) { _ in }
        #expect(outcome.message.contains("Not transcribed (the transcription failed for longer than Kleoth keeps the audio): 00:00–03:25."))
        #expect(!outcome.message.contains("Is the import job"))
        #expect(outcome.message.contains("The retry landed at noon"))
    }

    /// A press takes over the span of a chunk in flight: the chunk's late
    /// result is recorded (Scribe billed it) but adds nothing.
    @Test func aPressTakesOverAChunkInFlight() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scribe = ScriptedScribe(Self.meetingWords, gateFirstCall: true)
        let tail = LiveTail(seconds: 400)
        let remote = Remote([Self.reply("mcp:t1", "Say: Ok.")])
        let session = session(dir: dir)
        await session.enableBackgroundText()
        let chunk = Task { await session.backgroundStep(tail: tail, transcriber: scribe, now: 150) }
        await wait { scribe.isWaiting }
        let outcome = try await session.check(.tail(tail, scribe, now: 250), press: press(remote)) { _ in }
        #expect(outcome.message.components(separatedBy: "Is the import job still failing").count == 2)
        scribe.open()
        let late = try #require(await chunk.value.chunk)
        #expect(late.outcome == "superseded")
        #expect(late.transcriptionCost != nil)
        let heard = try #require(await session.heard)
        #expect(heard.words.filter { $0.text == "Is" }.count == 1)
        let log = try #require(LiveCheckRecordStore(meetingDir: dir).load())
        #expect(log.checks.map { $0.kind ?? "" } == ["press", "chunk"])
    }

    /// The stop ends the chunks: one in flight is dropped, nothing more starts.
    @Test func theStopEndsTheBackground() async throws {
        let scribe = ScriptedScribe(Self.meetingWords, gateFirstCall: true)
        let tail = LiveTail(seconds: 400)
        let session = session()
        await session.enableBackgroundText()
        let chunk = Task { await session.backgroundStep(tail: tail, transcriber: scribe, now: 150) }
        await wait { scribe.isWaiting }
        await session.stopBackground()
        scribe.open()
        #expect(await chunk.value.chunk?.outcome == "superseded")
        #expect(await session.heard?.words.isEmpty == true)
    }

    static func reply(_ thread: String, _ text: String) -> Result<ProcessResult, Error> {
        LiveCheckSessionTests.reply(thread, text)
    }

    static func list(_ threads: [(id: String, title: String, created: String)]) -> Result<ProcessResult, Error> {
        LiveCheckSessionTests.list(threads)
    }
}
