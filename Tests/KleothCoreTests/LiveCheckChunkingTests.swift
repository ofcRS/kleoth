import Testing
import Foundation
@testable import KleothCore

/// Background transcription's pure parts (live-check design §11): when a
/// chunk is due, where it is cut, where its text safely ends, the backoff,
/// the session's words, and the ledger across chunks and presses. Invented
/// speech and timings.
@Suite struct LiveCheckChunkingTests {
    // MARK: - Scheduling

    @Test func aChunkIsDueOnlyAfterTheTarget() throws {
        #expect(LiveCheckChunking.nextSpan(through: 0, now: 149, oldestHeld: 0) == nil)
        let first = try #require(LiveCheckChunking.nextSpan(through: 0, now: 150, oldestHeld: 0))
        #expect(first == .init(start: 0, gapFrom: nil, searchStart: 130, searchEnd: 150))
        // The next one counts from where the text ends, not from the last cut.
        #expect(LiveCheckChunking.nextSpan(through: 141.3, now: 290, oldestHeld: 0) == nil)
        let second = try #require(LiveCheckChunking.nextSpan(through: 141.3, now: 295, oldestHeld: 0))
        #expect(second.start == 141.3)
        #expect(second.searchEnd == 295)
    }

    /// After Scribe failed for a while, one chunk catches up at most 300 s;
    /// what the ring no longer holds is a gap.
    @Test func anOverdueChunkIsCappedAndALostSpanIsAGap() throws {
        let overdue = try #require(LiveCheckChunking.nextSpan(through: 100, now: 500, oldestHeld: 0))
        #expect(overdue.start == 100)
        #expect(overdue.gapFrom == nil)
        #expect(overdue.searchEnd == 400)
        #expect(overdue.searchStart == 380)

        let lost = try #require(LiveCheckChunking.nextSpan(through: 100, now: 900, oldestHeld: 545))
        #expect(lost.gapFrom == 100)
        #expect(lost.start == 545)
        #expect(lost.searchEnd == 845)
    }

    @Test func backoffDoublesAndStopsAtFourMinutes() {
        #expect((0...6).map { LiveCheckChunking.retryDelay(afterFailures: $0) } == [0, 30, 60, 120, 240, 240, 240])
    }

    /// The ring at the defaults holds a whole overdue chunk plus the overlap.
    @Test func theRingHoldsTheLongestChunk() {
        let settings = LiveCheckSettings(backgroundTranscription: true)
        #expect(Double(settings.tailSeconds) >= LiveCheckChunking.maximumSpanSeconds + LiveCheckLedger.overlapSeconds + LiveCheckChunking.ringMarginSeconds)
        var short = settings
        short.windowSeconds = 60
        #expect(Double(short.tailSeconds) >= LiveCheckChunking.maximumSpanSeconds + LiveCheckLedger.overlapSeconds + LiveCheckChunking.ringMarginSeconds)
    }

    // MARK: - The cut

    /// 20 s at 0.05 s hops (400 hops); speech is 0.05, silence 0.001.
    private func envelope(_ quiet: [Range<Int>], count: Int = 400) -> [Float] {
        (0..<count).map { index in quiet.contains { $0.contains(index) } ? 0.001 : 0.05 }
    }

    @Test func cutsInTheLongestPauseBothLanesShare() {
        // Mic pauses at 40..<50 and 200..<240; the system is quiet only at
        // 200..<230 and 300..<320.
        let mic = envelope([40..<50, 200..<240, 300..<310])
        let system = envelope([0..<60, 200..<230, 300..<320])
        let cut = LiveCheckChunking.cut(mic: mic, system: system, hopSeconds: 0.05, from: 130)
        #expect(abs(cut.at - (130 + 215 * 0.05)) < 1e-9)
        #expect(abs(cut.pauseSeconds - 1.5) < 1e-9)
    }

    @Test func ofTwoEqualPausesTheLaterOneWins() {
        let lane = envelope([20..<30, 300..<310])
        let cut = LiveCheckChunking.cut(mic: lane, system: lane, hopSeconds: 0.05, from: 0)
        #expect(abs(cut.at - 305 * 0.05) < 1e-9)
    }

    /// No pause on both lanes at once (one talks over the other's pauses):
    /// the quietest moment.
    @Test func withoutAPauseTheQuietestMoment() {
        let mic = envelope([0..<200])
        var system = envelope([200..<400])
        system[123] = 0.02
        let cut = LiveCheckChunking.cut(mic: mic, system: system, hopSeconds: 0.05, from: 10)
        #expect(abs(cut.pauseSeconds - 0.05) < 1e-9)
        #expect(abs(cut.at - (10 + 123.5 * 0.05)) < 1e-9)
    }

    /// A noisy room never drops under the speech floor: the lane's own
    /// quiet level counts as silence.
    @Test func aNoisyRoomStillHasPauses() {
        let room: [Float] = (0..<400).map { (100..<130).contains($0) ? 0.006 : 0.05 }
        let lane = room.enumerated().map { index, value in index % 7 == 0 && value < 0.01 ? 0.008 : value }
        let cut = LiveCheckChunking.cut(mic: lane, system: [Float](repeating: 0.0005, count: 400), hopSeconds: 0.05, from: 0)
        #expect(cut.pauseSeconds > 0)
        #expect((100 * 0.05)...(130 * 0.05) ~= cut.at)
    }

    // MARK: - The safe end

    @Test func aWordCutOffByTheEndIsLeftForTheNextChunk() {
        let words: [(start: Double, end: Double)] = [(100, 100.4), (100.5, 100.9), (101.6, 102.1), (102.1, 149.9)]
        // Nothing near the end: the audio's end.
        #expect(LiveCheckChunking.committedEnd(words: Array(words.prefix(3)), audioEnd: 150, keepFrom: 100) == 150)
        // The last word ends 0.1 s before the end: the text stops between
        // it and the word before, which run into each other: a little
        // before its start (0.12 s), never on it.
        #expect(abs(LiveCheckChunking.committedEnd(words: words, audioEnd: 150, keepFrom: 100) - 101.98) < 1e-9)
        // With a gap before it: the middle of the gap.
        let spaced: [(start: Double, end: Double)] = [(140, 141), (149.5, 149.95)]
        #expect(LiveCheckChunking.committedEnd(words: spaced, audioEnd: 150, keepFrom: 100) == 145.25)
        // Words before keepFrom (the overlap) do not count, and the end is
        // never before keepFrom.
        #expect(LiveCheckChunking.committedEnd(words: [(98, 99), (100.1, 149.9)], audioEnd: 150, keepFrom: 100) == 100)
        #expect(LiveCheckChunking.committedEnd(words: [(99.9, 149.9)], audioEnd: 150, keepFrom: 100) == 150)
    }

    /// Touching words (no silence between them) and a boundary on the cut-off
    /// word's own start: the next pass times every word 20 ms earlier, so
    /// the word started before the boundary and was dropped by both passes.
    /// Backed off 0.12 s, each word is kept exactly once.
    @Test func touchingWordsTimedEarlierNextTimeAreKeptOnce() {
        func said(_ shift: Double) -> [LiveCheckWord] {
            [("The", 140.0, 140.5), ("job", 140.5, 141.0), ("runs", 141.0, 141.6), ("nightly", 149.6, 149.95)]
                .map { LiveCheckWord(start: $0.1 + shift, end: $0.2 + shift, speaker: .them, text: $0.0) }
        }
        // First pass: "nightly" is cut off by the end at 150, "runs" runs
        // straight into it... and so do the words before.
        let first = said(0)
        let touching = first.map { word -> LiveCheckWord in
            var word = word
            if word.text == "runs" { word.end = 149.6 }
            return word
        }
        let end = LiveCheckChunking.committedEnd(words: touching.map { ($0.start, $0.end) }, audioEnd: 150, keepFrom: 100)
        #expect(end < 149.6 - 0.1 && end >= 149.6 - LiveCheckChunking.touchingBackoffSeconds - 1e-9)
        var heard = LiveCheckHeard()
        heard.append(touching, from: 100, through: end)
        // The next chunk hears it all again, 20 ms earlier.
        let second = said(-0.02).map { word -> LiveCheckWord in
            var word = word
            if word.text == "runs" { word.end = 149.58 }
            return word
        }
        heard.append(second, from: end, through: 300)
        #expect(heard.words.map(\.text) == ["The", "job", "runs", "nightly"])
    }

    // MARK: - Words and the session's text

    private func token(_ text: String, _ start: Double?, _ end: Double?, type: String = "word", speaker: String = "speaker_1") -> ScribeWord {
        ScribeWord(text: text, start: start, end: end, type: type, speakerId: speaker)
    }

    @Test func tokensBecomeWordsWithTheirSpacing() {
        let tokens = [
            token("Is", 0.0, 0.2), token(" ", 0.2, 0.3, type: "spacing"), token("it", 0.3, 0.5),
            token("(laughs)", 0.5, 0.9, type: "audio_event"), token("?", nil, nil), token(" ", nil, nil, type: "spacing"),
            token("Yes", 0.9, 1.1, speaker: "speaker_0"),
        ]
        let words = LiveCheckTranscript.words(tokens, offset: 60) { $0.speakerId == "speaker_0" ? .you : .them }
        #expect(words.map(\.text) == ["Is", "it?", "Yes"])
        #expect(words.map(\.start) == [60, 60.3, 60.9])
        #expect(words.map(\.leading) == ["", " ", " "])
        #expect(LiveCheckTranscript.lines(words) == [
            LiveCheckLine(start: 60, speaker: .them, text: "Is it?"), LiveCheckLine(start: 60.9, speaker: .you, text: "Yes"),
        ])
    }

    private func word(_ text: String, _ start: Double, _ speaker: LiveCheckSpeaker = .them) -> LiveCheckWord {
        LiveCheckWord(start: start, end: start + 0.3, speaker: speaker, text: text)
    }

    /// Chunks join without loss or repeats: a chunk's words from where the
    /// text ends, a lost span as a gap, a line across a cut read as one.
    @Test func theHeardTextJoinsChunksWordByWord() {
        var heard = LiveCheckHeard()
        heard.append([word("The", 10), word("import", 10.4), word("job", 148.6)], from: 0, through: 148.5)
        #expect(heard.words.map(\.text) == ["The", "import"])
        #expect(heard.through == 148.5)
        // The next chunk hears the overlap again: only what starts at 148.5 is new.
        heard.append([word("import", 10.4), word("job", 148.6), word("failed", 149)], from: 148.5, through: 290)
        #expect(heard.words.map(\.text) == ["The", "import", "job", "failed"])
        // A span that ends before the text does adds nothing.
        heard.append([word("late", 200)], from: 150, through: 200)
        #expect(heard.words.count == 4)
        // Scribe failed past the ring: the next text starts later, with a gap.
        heard.append([word("Then", 700)], from: 650, through: 800)
        #expect(heard.gaps == [LiveCheckGap(from: 290, to: 650, cause: .failed)])
        #expect(heard.gaps(from: 400) == [LiveCheckGap(from: 400, to: 650)])
        // A gap the background left while it was off or held says so.
        heard.append([word("Later", 1_200)], from: 1_100, through: 1_300, gapCause: .off)
        #expect(heard.gaps.last == LiveCheckGap(from: 800, to: 1_100, cause: .off))
        #expect(heard.words(from: 0, before: 700).map(\.text) == ["The", "import", "job", "failed"])
        #expect(heard.gaps(from: 700) == [LiveCheckGap(from: 800, to: 1_100, cause: .off)])
        #expect(heard.gaps(from: 1_100).isEmpty)
        // The words before and after the cut at 148.5 are one line again.
        #expect(heard.lines(from: 0).first == LiveCheckLine(start: 10, speaker: .them, text: "The import"))
        #expect(heard.lines(from: 148.6).first?.text == "job failed")
        #expect(heard.words(from: 149).map(\.text) == ["failed", "Then", "Later"])
    }

    // MARK: - The ledger with background text

    /// The first press sends everything since 00:00 and transcribes only
    /// what the chunks have not; the next sends from where it stopped.
    @Test func pressesSendTheWholeMeetingAndTranscribeOnlyTheRemainder() {
        var ledger = LiveCheckLedger()
        let first = ledger.plan(now: 1_653, oldestHeld: 1_298, heardThrough: 1_590)
        #expect(first.number == 1)
        #expect(first.continues == nil)
        #expect(first.messageFrom == 0)
        #expect(first.keepFrom == 1_590)
        #expect(first.audioStart == 1_588.5)
        #expect(first.audioEnd == 1_653)
        #expect(first.hasNewAudio)
        ledger.commit(first)

        let second = ledger.plan(now: 1_700, oldestHeld: 1_345, heardThrough: 1_652.6)
        #expect(second.number == 2)
        #expect(second.continues == 1)
        #expect(second.messageFrom == 1_653)
        #expect(second.keepFrom == 1_652.6)
        ledger.commit(second)
        #expect(ledger.sentThrough == 1_700)
    }

    /// A press right after a chunk has (almost) nothing to transcribe, and
    /// still sends the chunks' text. A background behind is caught up as far
    /// back as the ring holds, whatever the window: with a 60 s window, the
    /// last chunk ending at 290 and a press at 400, the ring (360 s) still
    /// holds 290, so all of 290–400 is transcribed and nothing is a gap. Only
    /// what the ring let go of is.
    @Test func aPressAfterAChunkOrFarBehindIt() {
        let ledger = LiveCheckLedger()
        let ring = Double(LiveCheckSettings(windowSeconds: 60, backgroundTranscription: true).tailSeconds)
        #expect(ring == 360)
        let fresh = ledger.plan(now: 400, oldestHeld: LiveCheckChunking.oldestHeld(now: 400, ringSeconds: ring), heardThrough: 399)
        #expect(!fresh.hasNewAudio)
        #expect(fresh.messageFrom == 0)
        let behind = ledger.plan(now: 400, oldestHeld: LiveCheckChunking.oldestHeld(now: 400, ringSeconds: ring), heardThrough: 290)
        #expect(behind.keepFrom == 290)
        #expect(behind.audioStart == 288.5)
        #expect(behind.messageFrom == 0)
        // Far behind: from the ring's oldest safe moment (1000 − 360 + 5).
        let far = ledger.plan(now: 1_000, oldestHeld: LiveCheckChunking.oldestHeld(now: 1_000, ringSeconds: ring), heardThrough: 200)
        #expect(far.keepFrom == 645)
        #expect(far.audioStart == 645)
        #expect(far.messageFrom == 0)
    }

    /// Without a commit (no answer) the next press sends the same span again.
    @Test func onlyAnAnswerMovesTheBackgroundLedger() {
        let ledger = LiveCheckLedger()
        let plan = ledger.plan(now: 500, oldestHeld: 145, heardThrough: 450)
        let again = ledger.plan(now: 520, oldestHeld: 165, heardThrough: 498)
        #expect(plan.messageFrom == 0)
        #expect(again.messageFrom == 0)
        #expect(again.number == 1)
    }
}
