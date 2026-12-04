import AVFoundation
import Foundation
import KleothCore

/// How the tail's words get You/Them (live-check design §3.2, decision 5).
public enum LiveTailAttribution: String, Sendable, CaseIterable {
    /// The lanes mixed to one mono file, one diarized Scribe call, each word
    /// decided by `ChannelAttribution` from the two lanes' energy — the
    /// meeting transcript's own method, billed once. The app's choice.
    case mixed
    /// One Scribe call per lane, in parallel: the mic's words are You, the
    /// system's Them. Billed twice; on speakers the mic also carries the
    /// other side, which then shows up twice. Kept for the probe.
    case lanes
}

/// What a press's (or a background chunk's) transcription produced.
public struct LiveTailTranscript: Sendable {
    /// The words from `keepFrom` on, meeting clock, in time order: what the
    /// session keeps (design §11).
    public var words: [LiveCheckWord]
    /// The words as lines (the lanes mode groups each lane apart).
    public var lines: [LiveCheckLine]
    /// Audio seconds Scribe bills for (both lanes when sent apart).
    public var billedSeconds: Double
    /// Wall clock of the whole step: mix, encode, upload, Scribe.
    public var seconds: TimeInterval
    /// Scribe calls made (0 when both lanes were silent).
    public var calls: Int
    public var languageCode: String?
    /// Where the text safely ends, meeting clock: the audio's end, or before
    /// a word Scribe heard cut off by it (`LiveCheckChunking.committedEnd`).
    /// The session's text continues from here (design §11).
    public var committedEnd: Double

    /// `lines` nil = the words grouped in time order.
    public init(
        words: [LiveCheckWord], lines: [LiveCheckLine]? = nil, billedSeconds: Double, seconds: TimeInterval, calls: Int,
        languageCode: String?, committedEnd: Double
    ) {
        self.words = words
        self.lines = lines ?? LiveCheckTranscript.lines(words)
        self.billedSeconds = billedSeconds
        self.seconds = seconds
        self.calls = calls
        self.languageCode = languageCode
        self.committedEnd = committedEnd
    }
}

/// The tail → lines seam: ``LiveTailTranscriber`` in the app and the probe,
/// a scripted one in the session's tests.
public protocol LiveCheckTranscribing: Sendable {
    /// Transcribes `snapshot`; words that start before `keepFrom` (meeting
    /// clock) are dropped (an earlier press or chunk has them).
    func transcribe(_ snapshot: LiveTailSnapshot, keepFrom: Double) async throws -> LiveTailTranscript
}

/// The tail → Scribe → lines on the meeting clock. Works on a
/// ``LiveTailSnapshot`` (plain arrays), so the probe and the tests drive the
/// same code as the app.
public struct LiveTailTranscriber: LiveCheckTranscribing {
    public let scribe: any Transcriber
    public let keyterms: [String]
    public let attribution: LiveTailAttribution

    /// A lane holds speech when at least ``minimumVoicedSeconds`` of its
    /// 50 ms hops reach this RMS (−50 dBFS); otherwise (room tone, a muted
    /// mic, a click) it is not sent. Judged per hop, never over the whole
    /// span: one quiet sentence in a five-minute window averages below any
    /// sensible floor.
    public static let speechHopRMS: Float = 0.003
    public static let minimumVoicedSeconds = 0.25
    public static let hopSeconds = 0.05

    /// Whether a lane's per-hop envelope (``LiveCheckAudio/envelope(_:sampleRate:hopSeconds:)``
    /// at ``hopSeconds``) holds speech.
    static func isVoiced(_ envelope: [Float]) -> Bool {
        let needed = max(1, Int((minimumVoicedSeconds / hopSeconds).rounded()))
        var loud = 0
        for value in envelope where value >= speechHopRMS {
            loud += 1
            if loud >= needed { return true }
        }
        return false
    }
    /// AAC for the upload: 16 kHz mono tops out at 48 kbps (`AudioFormat.maxAACBitRate`).
    static let bitRate = 48_000

    public init(scribe: any Transcriber, keyterms: [String], attribution: LiveTailAttribution = .mixed) {
        self.scribe = scribe
        self.keyterms = keyterms
        self.attribution = attribution
    }

    /// One attempt's wall-clock budget, and one retry 1 s after a transient
    /// failure (`DictationTranscription`'s policy, with a budget for minutes
    /// of audio). The press's own deadline bounds the whole.
    public static func policy(audioSeconds: Double) -> DictationTranscription.Policy {
        DictationTranscription.Policy(attempts: 2, budget: min(60, 20 + 0.15 * audioSeconds), retryDelay: 1)
    }

    /// Transcribes `snapshot`; words that start before `keepFrom` (meeting
    /// clock) are dropped (the previous press sent them).
    public func transcribe(_ snapshot: LiveTailSnapshot, keepFrom: Double) async throws -> LiveTailTranscript {
        let started = ContinuousClock.now
        let micEnergy = LiveCheckAudio.envelope(snapshot.mic, hopSeconds: Self.hopSeconds)
        let systemEnergy = LiveCheckAudio.envelope(snapshot.system, hopSeconds: Self.hopSeconds)
        let micVoiced = Self.isVoiced(micEnergy)
        let systemVoiced = Self.isVoiced(systemEnergy)
        let duration = snapshot.duration
        let audioEnd = snapshot.start + duration
        guard micVoiced || systemVoiced else {
            return LiveTailTranscript(
                words: [], billedSeconds: 0, seconds: Self.seconds(since: started), calls: 0, languageCode: nil, committedEnd: audioEnd
            )
        }
        switch attribution {
        case .mixed:
            let file = try Self.temporaryFile()
            defer { try? FileManager.default.removeItem(at: file) }
            try Self.writeMix(mic: snapshot.mic, system: snapshot.system, to: file)
            var options = ScribeOptions.meeting(keyterms: keyterms)
            options.diarize = true
            options.tagAudioEvents = false
            let result = try await DictationTranscription.run(
                scribe, fileURL: file, options: options, policy: Self.policy(audioSeconds: duration)
            )
            let words = ChannelAttribution.attribute(
                words: result.response.words ?? [],
                micEnergy: micEnergy,
                systemEnergy: systemEnergy,
                hopSeconds: Self.hopSeconds
            ).words
            let kept = LiveCheckTranscript.words(words, offset: snapshot.start) { $0.speakerId == "speaker_0" ? .you : .them }
                .filter { $0.start >= keepFrom }
            return LiveTailTranscript(
                words: kept, billedSeconds: duration, seconds: Self.seconds(since: started), calls: 1,
                languageCode: result.response.languageCode,
                committedEnd: Self.committedEnd(kept, snapshot: snapshot, micEnergy: micEnergy, systemEnergy: systemEnergy, keepFrom: keepFrom)
            )
        case .lanes:
            var options = ScribeOptions.meeting(keyterms: keyterms)
            options.diarize = false
            options.tagAudioEvents = false
            async let mic = micVoiced ? lane(snapshot.mic, options: options, duration: duration) : nil
            async let system = systemVoiced ? lane(snapshot.system, options: options, duration: duration) : nil
            let (micResponse, systemResponse) = try await (mic, system)
            let calls = (micVoiced ? 1 : 0) + (systemVoiced ? 1 : 0)
            let micWords = micResponse?.words ?? [], systemWords = systemResponse?.words ?? []
            let kept = (LiveCheckTranscript.words(micWords, offset: snapshot.start) { _ in .you }
                + LiveCheckTranscript.words(systemWords, offset: snapshot.start) { _ in .them })
                .filter { $0.start >= keepFrom }
                .enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
            return LiveTailTranscript(
                words: kept,
                lines: LiveCheckTranscript.lines(micWords: micWords, systemWords: systemWords, offset: snapshot.start, keepFrom: keepFrom),
                billedSeconds: duration * Double(calls), seconds: Self.seconds(since: started), calls: calls,
                languageCode: systemResponse?.languageCode ?? micResponse?.languageCode,
                committedEnd: Self.committedEnd(kept, snapshot: snapshot, micEnergy: micEnergy, systemEnergy: systemEnergy, keepFrom: keepFrom)
            )
        }
    }

    /// The words' safe end (`LiveCheckChunking.committedEnd`), with the
    /// speech that runs into the snapshot's end.
    static func committedEnd(
        _ words: [LiveCheckWord], snapshot: LiveTailSnapshot, micEnergy: [Float], systemEnergy: [Float], keepFrom: Double
    ) -> Double {
        let trailing = LiveCheckChunking.trailingSpeech(
            mic: micEnergy, system: systemEnergy, hopSeconds: hopSeconds, from: snapshot.start, floor: speechHopRMS
        )
        return LiveCheckChunking.committedEnd(
            words: words.map { ($0.start, $0.end) }, audioEnd: snapshot.start + snapshot.duration, keepFrom: keepFrom,
            trailingSpeech: trailing
        )
    }

    private func lane(_ samples: [Float], options: ScribeOptions, duration: Double) async throws -> ScribeResponse {
        let file = try Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.write(samples, to: file)
        return try await DictationTranscription.run(scribe, fileURL: file, options: options, policy: Self.policy(audioSeconds: duration)).response
    }

    // MARK: - Audio files

    static func temporaryFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-live-check", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tail-\(UUID().uuidString).m4a")
    }

    /// The two lanes balanced and summed, as `ChannelAudio.mixToMono` does
    /// for a whole meeting: each lane toward the same loudness (a quiet mic
    /// is not drowned), summed, the peak held under full scale.
    static func writeMix(mic: [Float], system: [Float], to url: URL) throws {
        let count = max(mic.count, system.count)
        var mix = [Float](repeating: 0, count: count)
        for lane in [mic, system] where !lane.isEmpty {
            var balanced = lane
            if let gain = ChannelAudio.loudnessGain(rms: LiveCheckAudio.rms(lane[...])) {
                balanced.withUnsafeMutableBufferPointer { ChannelAudio.apply(gain: gain, to: $0.baseAddress!, count: $0.count) }
            }
            for i in 0..<balanced.count { mix[i] += balanced[i] }
        }
        let peak = mix.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0.97 {
            let scale = 0.97 / peak
            for i in 0..<mix.count { mix[i] *= scale }
        }
        try write(mix, to: url)
    }

    /// Mono 16 kHz AAC, written in chunks.
    static func write(_ samples: [Float], to url: URL) throws {
        let rate = LiveCheckAudio.sampleRate
        let file = try AudioFormat.openAACFile(at: url, sampleRate: rate, channels: 1, bitRate: bitRate)
        guard let format = AudioFormat.pcmFloat32(sampleRate: rate, channels: 1) else {
            throw ChannelAudio.AudioError.formatUnavailable
        }
        let chunk = 16_384
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)),
              let channel = buffer.floatChannelData?[0] else {
            throw ChannelAudio.AudioError.bufferAllocationFailed
        }
        var offset = 0
        try samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            while offset < source.count {
                let run = min(chunk, source.count - offset)
                channel.update(from: base + offset, count: run)
                buffer.frameLength = AVAudioFrameCount(run)
                try file.write(from: buffer)
                offset += run
            }
        }
    }

    static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}
