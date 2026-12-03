import Testing
import Foundation
@testable import KleothCore

/// Words → lines, which part of the call a press sends, and how a reply
/// splits for the card (live-check design §3.3, §3.5). Invented speech.
@Suite struct LiveCheckTranscriptTests {
    private func word(_ text: String, _ start: Double, _ end: Double, _ speaker: String = "speaker_1") -> ScribeWord {
        ScribeWord(text: text, start: start, end: end, type: "word", speakerId: speaker)
    }
    private func space(_ at: Double, _ speaker: String = "speaker_1") -> ScribeWord {
        ScribeWord(text: " ", start: at, end: at, type: "spacing", speakerId: speaker)
    }

    @Test func groupsBySpeakerAndPauseOnTheMeetingClock() {
        let words = [
            word("Is", 0.0, 0.2), space(0.2), word("it", 0.25, 0.4), space(0.4), word("green?", 0.45, 0.9),
            ScribeWord(text: "(laughs)", start: 1.0, end: 1.5, type: "audio_event", speakerId: "speaker_1"),
            word("Yes.", 1.25, 1.5, "speaker_0"),
            word("Also", 5.0, 5.3, "speaker_0"),   // 3.5 s pause: a new line
        ]
        let lines = LiveCheckTranscript.lines(attributedWords: words, offset: 100, keepFrom: 0)
        #expect(lines == [
            LiveCheckLine(start: 100, speaker: .them, text: "Is it green?"),
            LiveCheckLine(start: 101.25, speaker: .you, text: "Yes."),
            LiveCheckLine(start: 105, speaker: .you, text: "Also"),
        ])
    }

    @Test func dropsWordsTheLastPressSent() {
        let words = [word("old", 0, 0.5), space(0.5), word("new", 2.0, 2.4), space(2.4), word("words", 2.5, 2.9)]
        let lines = LiveCheckTranscript.lines(attributedWords: words, offset: 10, keepFrom: 11.5)
        #expect(lines == [LiveCheckLine(start: 12, speaker: .them, text: "new words")])
    }

    @Test func twoLanesMergeInTimeOrder() {
        let mic = [word("Checking.", 3, 3.5, "speaker_0")]
        let system = [word("Is", 1, 1.2), space(1.2), word("it", 1.3, 1.5), word("Thanks.", 6, 6.4)]
        let lines = LiveCheckTranscript.lines(micWords: mic, systemWords: system, offset: 0, keepFrom: 0)
        #expect(lines.map(\.speaker) == [.them, .you, .them])
        #expect(lines.map(\.text) == ["Is it", "Checking.", "Thanks."])
    }

    // MARK: - Ledger

    @Test func firstPressTakesTheWindow() {
        let plan = LiveCheckLedger().plan(now: 1000, windowSeconds: 300)
        #expect(plan == .init(number: 1, audioStart: 700, audioEnd: 1000, keepFrom: 700, continues: nil, hasNewAudio: true))
        let early = LiveCheckLedger().plan(now: 40, windowSeconds: 300)
        #expect(early.audioStart == 0)
    }

    @Test func laterPressSendsOnlyTheNewPartWithAnOverlap() {
        var ledger = LiveCheckLedger()
        ledger.commit(ledger.plan(now: 1000, windowSeconds: 300))
        let plan = ledger.plan(now: 1120, windowSeconds: 300)
        #expect(plan.number == 2)
        #expect(plan.continues == 1)
        #expect(plan.keepFrom == 1000)
        #expect(plan.audioStart == 998.5)
        #expect(plan.audioEnd == 1120)
    }

    @Test func aLongGapStartsFromTheWindowAgain() {
        var ledger = LiveCheckLedger()
        ledger.commit(ledger.plan(now: 1000, windowSeconds: 300))
        let plan = ledger.plan(now: 2000, windowSeconds: 300)
        #expect(plan.continues == nil)
        #expect(plan.audioStart == 1700)
        #expect(plan.number == 2)
    }

    @Test func aPressRightAfterTheLastHasNothingNew() {
        var ledger = LiveCheckLedger()
        ledger.commit(ledger.plan(now: 1000, windowSeconds: 300))
        #expect(ledger.plan(now: 1001, windowSeconds: 300).hasNewAudio == false)
        #expect(ledger.plan(now: 1003, windowSeconds: 300).hasNewAudio)
    }

    @Test func aFailedPressCommitsNothing() {
        let ledger = LiveCheckLedger()
        _ = ledger.plan(now: 1000, windowSeconds: 300)
        #expect(ledger.plan(now: 1100, windowSeconds: 300).number == 1)
    }

    // MARK: - Answer

    @Test func splitsDetailAndSay() {
        let answer = LiveCheckAnswer(reply: "The export job failed at 02:10.\nRoot cause: a timeout in the worker.\n\nSay: It failed overnight on a worker timeout; a fix is in review.")
        #expect(answer.say == "It failed overnight on a worker timeout; a fix is in review.")
        #expect(answer.detail == "The export job failed at 02:10.\nRoot cause: a timeout in the worker.")
    }

    @Test func toleratesMarkdownAndTakesTheLastSay() {
        let answer = LiveCheckAnswer(reply: "Say: draft\n- found it in `billing`\n**Say:** \"It's the **billing** repo.\"")
        #expect(answer.say == "It's the billing repo.")
        #expect(answer.detail == "Say: draft\n- found it in `billing`")
        #expect(LiveCheckAnswer(reply: "> Say: quoted").say == "quoted")
        #expect(LiveCheckAnswer(reply: "say: lower case").say == "lower case")
    }

    @Test func aWrappedSayStaysWholeAndNoSayShowsAll() {
        let wrapped = LiveCheckAnswer(reply: "Detail.\nSay: The first half\nand the second half.")
        #expect(wrapped.say == "The first half and the second half.")
        #expect(wrapped.detail == "Detail.")
        let plain = LiveCheckAnswer(reply: "  I could not reach the database.\n")
        #expect(plain.say == nil)
        #expect(plain.detail == "I could not reach the database.")
        #expect(LiveCheckAnswer(reply: "Essay: nope").say == nil)
        #expect(LiveCheckAnswer(reply: "Say:").say == nil)
    }
}

/// The press logic (design §3.4).
@Suite struct LiveCheckMachineTests {
    @Test func pressWithoutAMeetingShowsANoticeAndSendsNothing() {
        var machine = LiveCheckMachine()
        #expect(machine.press(problem: "No meeting is recording.") == [.show])
        #expect(machine.phase == .notice("No meeting is recording."))
        // The second press dismisses it.
        #expect(machine.press(problem: "No meeting is recording.") == [.hide])
        #expect(machine.phase == .hidden)
    }

    @Test func oneRequestAtATime() {
        var machine = LiveCheckMachine()
        let now = Date(timeIntervalSince1970: 100)
        #expect(machine.press(problem: nil, now: now) == [.start, .show])
        #expect(machine.phase == .transcribing(since: now))
        #expect(machine.press(problem: nil) == [.show])          // focuses, never a second request
        machine.asking(now: now)
        #expect(machine.press(problem: nil) == [.show])
        machine.answered(LiveCheckAnswer(reply: "Say: Done."))
        #expect(machine.phase == .answered(LiveCheckAnswer(reply: "Say: Done.")))
        #expect(machine.press(problem: nil) == [.hide])          // dismiss
        #expect(machine.press(problem: nil).contains(.start))   // the next press asks again
    }

    @Test func closeCancelsInFlightAndLateResultsAreIgnored() {
        var machine = LiveCheckMachine()
        _ = machine.press(problem: nil)
        #expect(machine.close() == [.cancel, .hide])
        machine.answered(LiveCheckAnswer(reply: "late"))
        machine.failed("late", canRetry: true)
        #expect(machine.phase == .hidden)
        #expect(machine.close() == [.hide])
    }

    @Test func retryOnlyFromARetryableFailure() {
        var machine = LiveCheckMachine()
        _ = machine.press(problem: nil)
        machine.failed("Couldn't reach devbox over SSH.", canRetry: true)
        #expect(machine.retry(asking: true) == [.start, .show])
        #expect(machine.phase.isInFlight)
        machine.failed("t3 isn't installed.", canRetry: false)
        #expect(machine.retry(asking: true) == [])
    }

    @Test func expiryHidesOnlyWhatItWasSetFor() {
        var machine = LiveCheckMachine()
        _ = machine.press(problem: nil)
        let answer = LiveCheckAnswer(reply: "Say: A.")
        machine.answered(answer)
        #expect(machine.expire(.answered(LiveCheckAnswer(reply: "Say: B."))) == [])
        #expect(machine.expire(.answered(answer)) == [.hide])
        #expect(machine.cardVisible == false)
    }
}
