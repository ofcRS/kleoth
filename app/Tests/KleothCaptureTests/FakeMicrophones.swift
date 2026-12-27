import AVFoundation
import CoreAudio
import Foundation
@testable import KleothCapture

/// A microphone fed by hand. Its relay is the real one.
final class FakeUnit: MicrophoneUnit {
    let device: AudioObjectID
    let format: AVAudioFormat
    var latency = 0.0
    var refusesToStart = false
    /// Sends 10 ms of zeros as it starts, heard at this host second.
    var zerosAtStart: Double?
    var nextChange: MicrophoneChange = .keep
    var stillCaptures = true
    private(set) var isStopped = false
    /// Buffers fed from here on are taken.
    private(set) var isStarted = false
    private var relay: InputRelay?
    private var onEvent: (@Sendable (MicrophoneEvent) -> Void)?

    init(device: AudioObjectID, rate: Double = 48_000) {
        self.device = device
        format = InputUnit.clientFormat(sampleRate: rate, channels: 1)!
    }

    func start(
        held: Bool, waitsForSound: Bool, blockFrames: AVAudioFrameCount,
        onBuffer: @escaping InputRelay.Handler, onEvent: @escaping @Sendable (MicrophoneEvent) -> Void
    ) throws {
        if refusesToStart { isStopped = true; throw InputUnitError(step: "start", status: -50) }
        self.onEvent = onEvent
        relay = InputRelay(format: format, blockFrames: blockFrames, seconds: 30, held: held, waitsForSound: waitsForSound, onFirstAudio: { onEvent(.firstAudio) }, handler: onBuffer)
        isStarted = true
        if let zerosAtStart { hears(from: zerosAtStart, to: zerosAtStart + 0.01, zeros: true) }
    }

    func release(after time: Double?) { relay?.release(after: time) }
    func mute() { relay?.finish() }
    func stop() { isStopped = true; relay?.finish(); relay = nil }
    var bufferStart: Double? { relay?.firstBuffer }
    var audioStart: Double? { relay?.span.start }
    var audioEnd: Double? { relay?.span.end }
    var firstSound: Double? { relay?.firstSound }
    var isDelivering: Bool { relay?.isRunning ?? false }
    var droppedFrames: Int { relay?.dropped ?? 0 }
    var failedRenders: Int { 0 }
    func change(followsDefault: Bool) -> MicrophoneChange { nextChange }

    func says(_ event: MicrophoneEvent) { onEvent?(event) }

    /// A tone, or zeros, from host second `from` to `to`, in buffers of 10 ms.
    func hears(from: Double, to: Double, zeros: Bool = false) {
        let frames = Int(format.sampleRate / 100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames { buffer.floatChannelData![0][frame] = zeros ? 0 : 0.3 * sinf(Float(frame) * 0.1 + 0.1) }
        for index in 0..<Int(((to - from) * 100).rounded()) { relay?.push(buffer, at: from + Double(index) / 100) }
    }
}

/// The Mac the fakes live in. Its clock moves by hand and starts at 100.
final class FakeMac: @unchecked Sendable {
    var now = 100.0
    var picked: (id: AudioObjectID, isPick: Bool)? = (1, false)
    var systemInput: AudioObjectID? = 1
    var prepare: (FakeUnit) throws -> Void = { _ in }
    /// By the clock above; also the timer on a new unit's first sound, which is
    /// long here: on a busy machine a short one would fire while a test feeds the unit.
    var patience = 60.0
    var rates: [AudioObjectID: Double] = [:]
    private let lock = NSLock()
    private var units: [FakeUnit] = []
    /// `MicrophoneFeed` opens them on a queue of its own.
    var opened: [FakeUnit] { lock.withLock { units } }
    /// `count` were opened, and the last one runs.
    func hasOpened(_ count: Int) -> Bool { opened.count == count && opened[count - 1].isStarted }
    var allStopped: Bool { opened.allSatisfy { $0.isStopped } }

    func microphones(retryDelay: Double = 0.02) -> Microphones {
        Microphones(
            isDenied: { false },
            find: { _ in self.picked },
            systemInput: { self.systemInput },
            open: { device in
                let unit = FakeUnit(device: device, rate: self.rates[device] ?? 48_000)
                try self.prepare(unit)
                self.lock.withLock { self.units.append(unit) }
                return unit
            },
            now: { self.now },
            retryDelay: retryDelay, longestRetryDelay: 0.05, patience: self.patience
        )
    }
}
