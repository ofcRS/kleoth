import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import KleothCapture

/// `DictationCapture` over microphones that are fed by hand: how a session
/// starts, changes its microphone and ends, and what it says about the clip.
@MainActor @Suite struct DictationCaptureTests {
    private struct Refused: Error {}
    private typealias Mac = FakeMac

    /// Waits for what comes by the main queue.
    private func until(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(condition(), what)
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(30)) }

    // MARK: - Start and end

    @Test func aClipIsWhatTheMicrophoneHeard() throws {
        let mac = Mac(), capture = mac.capture()
        let url = try capture.start()
        #expect(try capture.start() == url)
        mac.opened[0].hears(from: 100.1, to: 102)
        mac.now = 102.02
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        defer { DictationCapture.discard(clip.fileURL) }
        #expect(abs(clip.durationSeconds - 1.9) < 0.001 && !clip.interrupted)
        #expect(mac.opened.count == 1 && mac.allStopped)
        #expect(!capture.isRunning)
        let file = try AVAudioFile(forReading: clip.fileURL)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 1.9) < 0.05)
    }

    @Test func aStartThatFailsLeavesNothingBehind() throws {
        let mac = Mac(), capture = mac.capture()
        let before = clips()
        mac.prepare = { $0.refusesToStart = true }
        #expect(throws: DictationCaptureError.self) { try capture.start() }
        mac.prepare = { _ in throw Refused() }
        #expect(throws: DictationCaptureError.self) { try capture.start() }
        mac.picked = nil
        #expect(throws: DictationCaptureError.self) { try capture.start() }
        #expect(!capture.isRunning)
        #expect(clips() == before)   // no await in this test: no other one of the suite writes meanwhile
        // Usable again.
        mac.picked = (1, false)
        mac.prepare = { _ in }
        let url = try capture.start()
        capture.cancel()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(mac.opened.last?.isStopped == true)
    }

    private func clips() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: DictationCapture.tempDirectory().path)) ?? [])
    }

    @Test func aPickedMicrophoneThatWontOpenGivesTheSystemInput() throws {
        let mac = Mac(), capture = mac.capture()
        mac.picked = (7, true)
        mac.prepare = { if $0.device == 7 { throw Refused() } }
        try capture.start()
        #expect(mac.opened.map { $0.device } == [1])
        capture.cancel()
    }

    // MARK: - Another microphone

    /// The old one goes on until the new one has audio, and what both heard is
    /// in the clip once, whatever their latencies and rates.
    @Test(arguments: [0.0, 0.12])
    func aChangeOfMicrophoneLosesAndDoublesNothing(newLatency: Double) async throws {
        let mac = Mac(), capture = mac.capture()
        mac.rates[2] = 16_000
        mac.prepare = { if $0.device == 2 { $0.latency = newLatency } }
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        #expect(!old.isStopped)
        old.hears(from: 101, to: 101.3)
        mac.opened[1].hears(from: 101.2, to: 101.8)
        await until("the old one is let go") { old.isStopped }
        mac.opened[1].hears(from: 101.8, to: 103)
        mac.now = 103
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        // A sound reaches the new one's samples `newLatency` later, so that much of the end is still under way.
        #expect(abs(clip.durationSeconds - (3 - newLatency)) < 0.01)
        #expect(!clip.interrupted)
        #expect(mac.allStopped)
    }

    /// A headset sends zeros until its link is up.
    @Test func theOldMicrophoneGoesOnThroughTheNewOnesZeros() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        mac.opened[1].hears(from: 101, to: 101.5, zeros: true)
        await settle()
        #expect(!old.isStopped)
        old.hears(from: 101, to: 101.6)
        mac.opened[1].hears(from: 101.5, to: 103)
        await until("the old one is let go") { old.isStopped }
        mac.now = 103
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 3) < 0.01 && !clip.interrupted)
    }

    /// A headset nobody held: its format changes as it is opened, and it sends
    /// only zeros until its link is up. No word is missing, so none is said to be.
    @Test(arguments: [true, false])
    func aHeadsetThatChangesWhileItWakesIsAnOrdinaryStart(firstBringsZeros: Bool) async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        if firstBringsZeros { old.hears(from: 100.1, to: 100.3, zeros: true) }
        old.stillCaptures = false
        old.nextChange = .reopen(1)
        mac.rates[1] = 16_000
        old.says(.changed)
        await until("it opens again") { mac.opened.count == 2 }
        mac.opened[1].hears(from: 100.8, to: 102.2, zeros: true)
        await until("it takes over") { old.isStopped }
        #expect(capture.firstSoundSeconds == nil)
        mac.opened[1].hears(from: 102.2, to: 104)
        mac.now = 104
        #expect(abs((capture.firstSoundSeconds ?? 0) - 2.2) < 0.001)
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - (firstBringsZeros ? 3.4 : 3.2)) < 0.01)
        #expect(!clip.interrupted)
        #expect(abs((capture.firstSoundSeconds ?? 0) - 2.2) < 0.001)
    }

    /// The old microphone works but nobody has spoken yet: one that filters
    /// noise sends zeros. The new one is still waking.
    @Test func aWorkingMicrophoneWithNoSoundYetGoesOnThroughTheNewOnesZeros() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 100.5, zeros: true)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        mac.opened[1].hears(from: 100.5, to: 102, zeros: true)
        await settle()
        #expect(!old.isStopped)
        old.hears(from: 100.5, to: 102.1)   // speech the new one hasn't
        mac.opened[1].hears(from: 102, to: 104)
        await until("the old one is let go") { old.isStopped }
        mac.now = 104
        #expect(abs((capture.firstSoundSeconds ?? 0) - 0.5) < 0.001)
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 4) < 0.01 && !clip.interrupted)
    }

    /// The same, but the old one dies meanwhile, before any sound: an ordinary
    /// cold start in the end, however long the new one's zeros were.
    @Test(arguments: [true, false])
    func zerosLeftOutBeforeAnySoundAreNotMissing(soundComes: Bool) async throws {
        let mac = Mac()
        mac.patience = soundComes ? 60 : 0.1
        let capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 100.3, zeros: true)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        old.stillCaptures = false
        old.says(.changed)
        await settle()
        #expect(!mac.opened[1].isStopped)
        mac.opened[1].hears(from: 100.4, to: 102.3, zeros: true)
        if soundComes { mac.opened[1].hears(from: 102.3, to: 105) }
        mac.now = 102.3
        await until("it takes over") { old.isStopped }
        if !soundComes { mac.opened[1].hears(from: 102.3, to: 105, zeros: true) }
        mac.now = 105
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 3) < 0.01 && !clip.interrupted)
    }

    /// Slow to open, and it changes before its first buffer: one more try, not two.
    @Test func aSlowMicrophoneThatChangesGetsOneMoreTry() async throws {
        let mac = Mac()
        mac.patience = 3
        let capture = mac.capture()
        mac.prepare = { if $0.device == 2 { mac.now += 4; $0.nextChange = .reopen(2); $0.stillCaptures = false } }
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        mac.opened[1].says(.changed)
        await until("it opens once more") { mac.opened.count == 3 }
        #expect(!capture.interrupted && !mac.opened[2].isStopped)
        mac.opened[2].says(.changed)
        await until("it is given up") { mac.allStopped }
        #expect(mac.opened.count == 3 && capture.interrupted)
        capture.cancel()
    }

    /// Still changing when the search is at its end: the new one brings audio,
    /// so it is taken, and the search starts over from it.
    @Test func aMicrophoneStillChangingAtTheEndOfTheSearchIsTaken() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(1)
        old.says(.changed)
        await until("it opens again") { mac.opened.count == 2 }
        let second = mac.opened[1]
        second.hears(from: 101, to: 103, zeros: true)
        second.nextChange = .reopen(1)
        second.stillCaptures = false
        mac.now = 100 + mac.patience + 2
        second.says(.changed)
        await until("it takes over") { old.isStopped }
        await until("the next one opens") { mac.opened.count == 3 }
        #expect(capture.isRunning && !capture.interrupted && !second.isStopped)
        mac.opened[2].hears(from: 103, to: 104)
        await until("the next one takes over") { second.isStopped }
        #expect(capture.isRunning)
        capture.cancel()
        #expect(mac.allStopped)
    }

    /// Opening alone took longer than the search may.
    @Test(arguments: [true, false])
    func aMicrophoneSlowToOpenGetsItsFirstBuffer(brings: Bool) async throws {
        let mac = Mac()
        mac.patience = 0.1
        let capture = mac.capture()
        mac.prepare = { if $0.device == 2 { mac.now += 4 } }
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        await settle()
        #expect(!mac.opened[1].isStopped && !old.isStopped)
        if brings {
            mac.opened[1].hears(from: 104, to: 105)
            await until("it takes over") { old.isStopped }
            #expect(!mac.opened[1].isStopped)
        } else {
            mac.now += 1.1
            await until("it is given up") { mac.allStopped }
        }
        #expect(capture.interrupted == !brings)
        capture.cancel()
    }

    /// One that won't open, or stays silent, costs nothing while the old one works.
    @Test(arguments: [true, false])
    func aMicrophoneThatFailsLeavesTheOldOne(opens: Bool) async throws {
        let mac = Mac()
        mac.patience = 0.1
        let capture = mac.capture()
        var tries = 0
        mac.prepare = { unit in
            guard unit.device == 2 else { return }
            tries += 1
            if !opens { unit.refusesToStart = true }
        }
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("it is tried") { tries >= (opens ? 1 : 3) }
        #expect(capture.isRunning && !old.isStopped)
        mac.now = 105   // past the patience
        let last = tries
        await until("the new one is let go") { mac.opened.dropFirst().allSatisfy { $0.isStopped } }
        await settle()
        #expect(tries == last && !old.isStopped)
        old.hears(from: 101, to: 105)
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 5) < 0.001 && !clip.interrupted)
        #expect(mac.allStopped)
    }

    /// Zeros are all the only microphone sends (one that filters noise, and
    /// nobody speaks): it is taken in the end, not given up.
    @Test func aSilentMicrophoneIsBetterThanNone() async throws {
        let mac = Mac()
        mac.patience = 0.1
        let capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        mac.opened[1].hears(from: 101, to: 102, zeros: true)
        mac.now = 102
        await until("it takes over") { old.isStopped }
        mac.opened[1].hears(from: 102, to: 104)
        mac.now = 104
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 3) < 0.01)
        #expect(clip.interrupted)   // a second is missing
    }

    /// The old one is dead: tried again until another opens, and the hole is said.
    @Test func aHoleInTheClipIsSaid() async throws {
        let mac = Mac(), capture = mac.capture()
        var tries = 0
        mac.prepare = { if $0.device == 2 { tries += 1; if tries < 3 { throw Refused() } } }
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the third try opens") { mac.opened.count == 2 }
        old.hears(from: 101, to: 101.5)   // muted: not written
        mac.opened[1].hears(from: 101.5, to: 103)
        await until("the new one takes over") { old.isStopped }
        mac.now = 103
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 2.5) < 0.01)
        #expect(clip.interrupted)
    }

    @Test func noMicrophoneLeftKeepsWhatWasHeard() async throws {
        let mac = Mac()
        mac.patience = 3
        let capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .giveUp
        old.says(.changed)
        await settle()
        #expect(!old.isStopped)   // still looking
        mac.now = 104.1
        await until("it is given up") { old.isStopped }
        #expect(capture.isRunning)
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 1) < 0.001 && clip.interrupted)
    }

    /// Released before the main queue heard of the new one's first audio.
    @Test func aStopDuringTheChangeKeepsTheNewMicrophonesAudio() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.stillCaptures = false
        old.nextChange = .reopen(1)
        old.says(.changed)
        await until("it opens again") { mac.opened.count == 2 }
        mac.opened[1].hears(from: 101.05, to: 101.5)
        mac.now = 101.5
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 1.45) < 0.01 && !clip.interrupted)
        #expect(mac.allStopped)
    }

    @Test func cancelDuringTheChangeStopsBoth() async throws {
        let mac = Mac(), capture = mac.capture()
        let url = try capture.start()
        mac.opened[0].nextChange = .reopen(2)
        mac.opened[0].says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        capture.cancel()
        #expect(mac.allStopped)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await settle()
        #expect(mac.opened.count == 2)   // no timer of a finished session opens another
    }

    /// The system input came back before the new one had audio.
    @Test func aChangeTakenBackKeepsTheOldMicrophone() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        let old = mac.opened[0]
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new microphone opens") { mac.opened.count == 2 }
        old.nextChange = .keep
        old.says(.changed)
        await until("the new one is dropped") { mac.opened[1].isStopped }
        #expect(!old.isStopped)
        capture.cancel()
    }

    @Test func aRestartOfCoreAudioLooksTheMicrophoneUpAgain() async throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        mac.opened[0].hears(from: 100, to: 101)
        mac.picked = (9, true)
        mac.opened[0].says(.serviceRestarted)
        await until("it opens under its new id") { mac.opened.last?.device == 9 }
        mac.opened[1].hears(from: 101.2, to: 102)
        await until("it takes over") { mac.opened[0].isStopped }
        mac.now = 102
        let clip = try #require(try capture.stop(minimumSeconds: 0.5))
        DictationCapture.discard(clip.fileURL)
        #expect(abs(clip.durationSeconds - 1.8) < 0.001 && !clip.interrupted)
    }

    /// The first try comes too early. The old ids are gone by then, so asking
    /// after the old device would lead to the system input.
    @Test func aRetryAfterARestartStillLooksForThePick() async throws {
        let mac = Mac(), capture = mac.capture()
        mac.picked = (7, true)
        try capture.start()
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.nextChange = .reopen(1)
        old.stillCaptures = false
        var tries = 0
        mac.prepare = { _ in tries += 1; if tries < 3 { throw Refused() } }
        mac.picked = (9, true)
        old.says(.serviceRestarted)
        await until("it opens") { mac.opened.count == 2 }
        #expect(mac.opened[1].device == 9)
        capture.cancel()
    }

    // MARK: - What the clip is worth

    @Test func aTapIsDroppedAndAHoldWithNoAudioIsSaid() throws {
        let mac = Mac(), capture = mac.capture()
        try capture.start()
        mac.opened[0].hears(from: 100.1, to: 100.4)
        mac.now = 100.4
        #expect(try capture.stop(minimumSeconds: 0.5) == nil)

        // The owner's case: held 3 s, the microphone came with the release.
        mac.now = 200
        let url = try capture.start()
        mac.opened[1].hears(from: 203, to: 203.1)
        mac.now = 203.1
        do {
            _ = try capture.stop(minimumSeconds: 0.5)
            Issue.record("a hold with no audio closed without a word")
        } catch DictationCaptureError.nothingRecorded {}
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!capture.isRunning)
    }

    @Test func theVerdictOnAClip() {
        func judge(_ held: Double, _ lead: Double?, _ captured: Double) -> ClipVerdict {
            .judge(held: held, lead: lead, captured: captured, minimum: 0.5)
        }
        #expect(judge(0.4, 0.1, 0.3) == .tooShort)
        #expect(judge(1.0, nil, 0) == .tooShort)
        #expect(judge(1.1, nil, 0) == .missed)
        #expect(judge(3.1, 3.0, 0.1) == .missed)
        #expect(judge(1.2, 0.75, 0.45) == .missed)
        #expect(judge(3, 0.17, 2.8) == .whole)
        #expect(judge(3, 0.9, 2.08) == .whole)       // a slow headset
        #expect(judge(5, 3, 2) == .partial)          // the first three seconds
        #expect(judge(2.5, 0.1, 1.84) == .partial)   // 0.56 s in the middle
        #expect(judge(2.5, 0.1, 2.2) == .whole)      // 0.2 s: a change that went well
        #expect(ClipVerdict.judge(held: 4, lead: 0.1, wakingGap: 0.5, captured: 3.4, minimum: 0.5) == .whole)
        #expect(ClipVerdict.judge(held: 5, lead: 0.1, wakingGap: 2.5, captured: 2.4, minimum: 0.5) == .partial)
        #expect(judge(1800, 0.1, 1798.5) == .whole)  // half an hour, clocks apart
    }
}

private extension FakeMac {
    @MainActor func capture() -> DictationCapture { DictationCapture(microphones: microphones()) }
}
