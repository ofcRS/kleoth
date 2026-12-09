import AVFoundation
import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// "Check that"'s in-memory tail (live-check design §3.2) on synthetic
/// buffers: every tap format a lane meets ends up as 16 kHz mono at the right
/// length and level, and a press's transcription sends what it should. No
/// microphone, no network.
@Suite struct LiveTailTests {
    private func format(rate: Double, channels: UInt32, discrete: Bool = false, interleaved: Bool = false) throws -> AVAudioFormat {
        if interleaved {
            return try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: true))
        }
        if discrete {
            let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
            return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
        }
        return try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
    }

    /// A 440 Hz tone at `amplitude` on the channels in `voiced`.
    private func tone(_ format: AVAudioFormat, frames: AVAudioFrameCount, start: Int, voiced: Set<Int>, amplitude: Float = 0.5) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let planes = try #require(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            let value = amplitude * sinf(2 * .pi * 440 * Float(start + frame) / Float(format.sampleRate))
            let channels = Int(format.channelCount)
            for channel in 0..<channels {
                let sample = voiced.contains(channel) ? value : 0
                if format.isInterleaved {
                    planes[0][frame * channels + channel] = sample
                } else {
                    planes[channel][frame] = sample
                }
            }
        }
        return buffer
    }

    /// Feeds `seconds` of tone through a feeder for `format`, in tap-sized buffers.
    private func feed(_ lane: LaneTail, format: AVAudioFormat, seconds: Double, voiced: Set<Int>) throws {
        let feeder = try #require(lane.makeFeeder(for: format, bufferSize: 4096))
        let total = Int(seconds * format.sampleRate)
        var written = 0
        while written < total {
            let frames = AVAudioFrameCount(min(4096, total - written))
            feeder.feed(try tone(format, frames: frames, start: written, voiced: voiced))
            written += Int(frames)
        }
    }

    /// (format, voiced channels): the MacBook's 3-channel array with a tone
    /// on one capsule only, a 48 kHz stereo tap with sound on the right only
    /// (a converter keeping the left would hear silence), the system tap's
    /// interleaved stereo, a 16 kHz headset.
    static let formats: [(rate: Double, channels: UInt32, discrete: Bool, interleaved: Bool, voiced: Set<Int>)] = [
        (44_100, 3, true, false, [2]),
        (48_000, 2, false, false, [1]),
        (48_000, 2, false, true, [1]),
        (16_000, 1, false, false, [0]),
        (24_000, 1, false, false, [0]),
    ]

    @Test(arguments: 0..<formats.count)
    func everyTapFormatBecomesSixteenKilohertzMono(_ index: Int) throws {
        let spec = Self.formats[index]
        let started = Date()
        let tail = LiveTail(seconds: 10)
        try feed(tail.mic, format: format(rate: spec.rate, channels: spec.channels, discrete: spec.discrete, interleaved: spec.interleaved), seconds: 2, voiced: spec.voiced)
        let elapsed = Date().timeIntervalSince(started)
        // Two seconds held, from where the clock was when the feeder was made:
        // near 0, or later on a busy machine, never after the feed returned.
        let held = tail.mic.cursorSeconds
        #expect(held > 1.9 && held < 2.05 + elapsed, "held \(held) s after \(elapsed) s")
        // A whole quarter second at or before the audio's start, so the window
        // below is exactly 16,000 samples and still inside the 2 s of tone.
        let start = (max(0, held - 2) * 4).rounded(.down) / 4
        let snapshot = tail.snapshot(from: start + 0.5, to: start + 1.5)
        #expect(snapshot.mic.count == 16_000)
        #expect(snapshot.system.allSatisfy { $0 == 0 })
        let rms = LiveCheckAudio.rms(snapshot.mic[...])
        // A tone of amplitude a on one of n channels, averaged: a/n peak, a/(n·√2) RMS.
        let expected = 0.5 / Float(spec.channels) / Float(2).squareRoot()
        #expect(abs(rms - expected) < expected * 0.1, "rms \(rms), expected \(expected)")
    }

    @Test func aLaneThatStartsLateIsPlacedOnTheSessionClock() throws {
        let started = Date()
        let tail = LiveTail(seconds: 10)
        Thread.sleep(forTimeInterval: 0.3)
        // The system tap comes up 0.3 s (or, on a busy machine, more) after the
        // session began: its second of audio starts where the clock was then.
        try feed(tail.system, format: format(rate: 48_000, channels: 2), seconds: 1, voiced: [0, 1])
        let elapsed = Date().timeIntervalSince(started)
        let cursor = tail.system.cursorSeconds
        #expect(cursor > 1.25 && cursor < 1.05 + elapsed, "cursor \(cursor) after \(elapsed) s")
        let start = cursor - 1
        let lead = tail.snapshot(from: 0, to: 0.25)
        #expect(lead.system.allSatisfy { $0 == 0 })
        #expect(LiveCheckAudio.rms(tail.snapshot(from: start + 0.3, to: start + 0.9).system[...]) > 0.3)
    }

    @Test func onlyTheNewestSecondsAreKept() throws {
        let tail = LiveTail(seconds: 1)
        try feed(tail.mic, format: format(rate: 16_000, channels: 1), seconds: 3, voiced: [0])
        let early = tail.snapshot(from: 0, to: 1)
        #expect(early.mic.allSatisfy { $0 == 0 })
        let late = tail.snapshot(from: tail.now - 0.9, to: tail.now)
        #expect(LiveCheckAudio.rms(late.mic[...]) > 0.3)
    }

    /// A press ends where both live lanes are: the system tap delivers every
    /// ~10 ms, the mic every ~85 ms, so ending at the newer lane would commit
    /// the mic's last buffer as sent before it arrived.
    @Test func aPressEndsWhereTheLaggingLiveLaneIs() {
        // Both live: the earlier one.
        #expect(LiveTail.endOfPress(lanes: [(99.9, true), (100.0, true)], clock: 100.0) == 99.9)
        // A lane never fed (no tap) or stalled past 2 s is not waited for.
        #expect(LiveTail.endOfPress(lanes: [(0, false), (100.0, true)], clock: 100.0) == 100.0)
        #expect(LiveTail.endOfPress(lanes: [(97.5, true), (100.0, true)], clock: 100.0) == 100.0)
        #expect(LiveTail.endOfPress(lanes: [(98.5, true), (100.0, true)], clock: 100.0) == 98.5)
        // A replay feeds faster than the clock: both are live.
        #expect(LiveTail.endOfPress(lanes: [(300, true), (299.5, true)], clock: 0.4) == 299.5)
        // Nothing live: the newest cursor.
        #expect(LiveTail.endOfPress(lanes: [(50, true), (40, true)], clock: 100) == 50)
        #expect(LiveTail.endOfPress(lanes: [(0, false), (0, false)], clock: 1) == 0)
    }

    @Test func aTailFedOnOneLaneEndsAtThatLane() throws {
        let tail = LiveTail(seconds: 10)
        try feed(tail.mic, format: format(rate: 16_000, channels: 1), seconds: 2, voiced: [0])
        #expect(!tail.system.hasFed)
        #expect(tail.now == tail.mic.cursorSeconds)
    }

    @Test func snapshotIsOnTheSixteenKilohertzGrid() {
        let tail = LiveTail(seconds: 5)
        let snapshot = tail.snapshot(from: 1.00003, to: 2.5)
        #expect(snapshot.start == 1.0)
        #expect(snapshot.mic.count == 24_000)
        #expect(snapshot.duration == 1.5)
        #expect(tail.snapshot(from: 3, to: 2).mic.isEmpty)
    }

    // MARK: - Transcription

    /// Records each call; answers with words at fixed times.
    final class FakeScribe: Transcriber, @unchecked Sendable {
        let usdPerHour = 0.22
        private let lock = NSLock()
        private(set) var options: [ScribeOptions] = []
        private(set) var durations: [Double] = []
        let words: [ScribeWord]

        init(words: [ScribeWord]) { self.words = words }

        func transcribe(fileURL: URL, options: ScribeOptions) async throws -> ScribeResponse {
            let file = try AVAudioFile(forReading: fileURL)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            #expect(file.processingFormat.channelCount == 1)
            #expect(file.fileFormat.sampleRate == 16_000)
            lock.withLock {
                self.options.append(options)
                durations.append(duration)
            }
            return ScribeResponse(words: words, languageCode: "en")
        }
    }

    private func voiced(_ seconds: Double, from: Double, to: Double) -> [Float] {
        let rate = LiveCheckAudio.sampleRate
        return (0..<Int(seconds * rate)).map { index in
            let t = Double(index) / rate
            return t >= from && t < to ? 0.3 * sinf(2 * .pi * 220 * Float(t)) : 0
        }
    }

    @Test func mixedSendsOneDiarizedFileAndAttributesByLane() async throws {
        // Them talks 1–3 s (system lane), You 4–6 s (mic lane).
        let snapshot = LiveTailSnapshot(start: 100, mic: voiced(8, from: 4, to: 6), system: voiced(8, from: 1, to: 3))
        let scribe = FakeScribe(words: [
            ScribeWord(text: "Is", start: 1.2, end: 1.5, type: "word", speakerId: "speaker_0"),
            ScribeWord(text: " ", start: 1.5, end: 1.5, type: "spacing", speakerId: "speaker_0"),
            ScribeWord(text: "it?", start: 1.6, end: 2.4, type: "word", speakerId: "speaker_0"),
            ScribeWord(text: "Checking.", start: 4.2, end: 5.5, type: "word", speakerId: "speaker_1"),
        ])
        let result = try await LiveTailTranscriber(scribe: scribe, keyterms: ["Kleoth"], attribution: .mixed)
            .transcribe(snapshot, keepFrom: 0)
        #expect(scribe.options.count == 1)
        #expect(scribe.options.first?.diarize == true)
        #expect(scribe.options.first?.keyterms == ["Kleoth"])
        #expect(abs((scribe.durations.first ?? 0) - 8) < 0.1)
        #expect(result.calls == 1)
        #expect(result.billedSeconds == 8)
        #expect(result.lines.map(\.speaker) == [.them, .you])
        #expect(result.lines.map(\.text) == ["Is it?", "Checking."])
        #expect(abs((result.lines.first?.start ?? 0) - 101.2) < 1e-9)
    }

    @Test func lanesSendsEachVoicedLaneAndBillsBoth() async throws {
        let snapshot = LiveTailSnapshot(start: 0, mic: voiced(4, from: 0, to: 2), system: voiced(4, from: 2, to: 4))
        let scribe = FakeScribe(words: [ScribeWord(text: "Hi.", start: 0.5, end: 0.9, type: "word", speakerId: "speaker_0")])
        let result = try await LiveTailTranscriber(scribe: scribe, keyterms: [], attribution: .lanes).transcribe(snapshot, keepFrom: 0)
        #expect(scribe.options.count == 2)
        #expect(scribe.options.allSatisfy { !$0.diarize })
        #expect(result.calls == 2)
        #expect(result.billedSeconds == 8)
        #expect(Set(result.lines.map(\.speaker)) == [.you, .them])
    }

    @Test func silenceIsNeverSent() async throws {
        let snapshot = LiveTailSnapshot(start: 0, mic: [Float](repeating: 0.0005, count: 32_000), system: [Float](repeating: 0, count: 32_000))
        let scribe = FakeScribe(words: [])
        let result = try await LiveTailTranscriber(scribe: scribe, keyterms: []).transcribe(snapshot, keepFrom: 0)
        #expect(scribe.options.isEmpty)
        #expect(result.calls == 0)
        #expect(result.lines.isEmpty)
        #expect(result.billedSeconds == 0)
    }

    /// One quiet second in a five-minute window: its RMS over the whole span
    /// is 0.0012, under the old whole-span floor (0.002), so the lane was
    /// never sent. Per hop it is plainly speech.
    @Test func oneQuietSentenceInALongWindowIsSent() async throws {
        let seconds = 300.0
        let quiet = voiced(seconds, from: 150, to: 151).map { $0 * 0.1 }   // 0.03 peak, 0.021 RMS
        #expect(LiveCheckAudio.rms(quiet[...]) < 0.002)
        let snapshot = LiveTailSnapshot(start: 0, mic: quiet, system: [Float](repeating: 0, count: quiet.count))
        let scribe = FakeScribe(words: [ScribeWord(text: "Yes.", start: 150.2, end: 150.6, type: "word", speakerId: "speaker_0")])
        let result = try await LiveTailTranscriber(scribe: scribe, keyterms: []).transcribe(snapshot, keepFrom: 0)
        #expect(scribe.options.count == 1)
        #expect(result.lines.map(\.text) == ["Yes."])
    }

    @Test func roomToneAndAClickAreNotSpeech() {
        let hop = Int(LiveTailTranscriber.hopSeconds * LiveCheckAudio.sampleRate)
        // Room tone at −60 dBFS with one 20 ms click at 0.5.
        var samples = (0..<(60 * Int(LiveCheckAudio.sampleRate))).map { index in 0.001 * sinf(Float(index) * 0.37) * 1.41 }
        for index in 0..<320 { samples[10 * hop + index] = 0.5 }
        let envelope = LiveCheckAudio.envelope(samples, hopSeconds: LiveTailTranscriber.hopSeconds)
        #expect(!LiveTailTranscriber.isVoiced(envelope))
        // Five loud hops (0.25 s) are enough.
        for index in 0..<(5 * hop) { samples[400 * hop + index] = 0.01 }
        #expect(LiveTailTranscriber.isVoiced(LiveCheckAudio.envelope(samples, hopSeconds: LiveTailTranscriber.hopSeconds)))
    }

    @Test func theMixKeepsAQuietMicAudible() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-mix-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let mic = voiced(4, from: 0, to: 2).map { $0 * 0.05 }     // a quiet mic
        let system = voiced(4, from: 2, to: 4)
        try LiveTailTranscriber.writeMix(mic: mic, system: system, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
        let micPart = LiveCheckAudio.rms(samples[4_000..<28_000])
        let systemPart = LiveCheckAudio.rms(samples[36_000..<60_000])
        #expect(micPart > systemPart * 0.3, "mic \(micPart) vs system \(systemPart)")
        #expect(samples.allSatisfy { abs($0) <= 1 })
    }
}
