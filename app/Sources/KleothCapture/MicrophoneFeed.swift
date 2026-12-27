import AVFoundation
import CoreAudio
import Foundation
import os

/// The microphone of a long recording (a meeting, a screen recording): opened
/// with ``InputUnit``, not an engine, and kept going until `stop`, whatever
/// happens to the device (docs/plans/2026-12-27-recording-microphone.md).
///
/// A new microphone runs before the old one ends and takes over at its first
/// sound; without any, it goes on looking. Dictation has a session of its own
/// (`DictationCapture`): a clip has to end and be judged, a recording only has
/// to go on.
///
/// `@unchecked Sendable`: everything below `control` runs on that queue, so a
/// change never blocks the main thread. `start` and `stop` wait for it.
final class MicrophoneFeed: @unchecked Sendable {
    /// A block, and the host second its first frame was heard (the device's latency taken off).
    typealias Handler = @Sendable (AVAudioPCMBuffer, Double) -> Void

    enum Report: Sendable {
        /// The microphone ended, and what comes next isn't there yet: the meter rests.
        case quiet
        /// None has worked for `Microphones.patience` seconds.
        case lost(String)
        /// One works again after `lost`.
        case back
        /// No audio up to this host second.
        case silence(Double)
    }

    private static let log = Logger(subsystem: "dev.kleoth", category: "Microphone")
    /// Silence is reported up to this long ago: a new microphone's first
    /// buffer was heard later than that.
    private static let silenceMargin = 0.5

    private let microphones: Microphones
    private let blockFrames: AVAudioFrameCount
    private let makeHandler: (AVAudioFormat) throws -> Handler
    private let report: @Sendable (Report) -> Void
    private let control = DispatchQueue(label: "dev.kleoth.microphone.control", qos: .userInitiated)

    private struct Open {
        var unit: any MicrophoneUnit
        var followsDefault: Bool
    }

    // On `control`.
    private var pick: String?
    private var current: Open?
    private var next: Open?
    /// `current` brings nothing usable any more. It stays open for a while, so
    /// a headset stays in call mode.
    private var spentSince: Double?
    private var wasLost = false
    /// Core Audio restarted and `current` has a device id from before.
    private var isIdStale = false
    private var tries = 0
    /// Microphones opened beside a working one, for nothing, since the last
    /// device event. Each may put a headset into call mode and out again.
    private var futileOpens = 0
    private static let mostFutileOpens = 4
    /// Counts the timers: only the latest one acts.
    private var turn = 0

    /// - Parameters:
    ///   - makeHandler: called with a microphone's format before it starts;
    ///     what it returns gets the blocks, one at a time, on the unit's queue.
    ///   - report: on the feed's own queue.
    init(
        microphones: Microphones = .forRecording, blockFrames: AVAudioFrameCount = 2048,
        makeHandler: @escaping (AVAudioFormat) throws -> Handler, report: @escaping @Sendable (Report) -> Void
    ) {
        self.microphones = microphones
        self.blockFrames = blockFrames
        self.makeHandler = makeHandler
        self.report = report
    }

    /// Opens the picked microphone, or the system input when it isn't there or
    /// won't start. Throws when neither works. Access denied is no error here:
    /// macOS sends zeros then, and the rest of the recording goes on.
    func start(_ pick: String?) throws {
        try control.sync {
            guard current == nil else { return }
            guard let device = microphones.find(pick) else { throw DictationCaptureError.noInputDevice }
            self.pick = pick
            do {
                current = Open(unit: try open(device.id), followsDefault: !device.isPick)
            } catch {
                guard device.isPick, let fallback = microphones.systemInput(), fallback != device.id else { throw error }
                Self.log.error("the picked microphone did not open (\(error.localizedDescription, privacy: .public)): using the system input")
                current = Open(unit: try open(fallback), followsDefault: true)
            }
        }
    }

    /// Ends the recording's microphone. No block arrives after it returns. Idempotent.
    func stop() {
        control.sync {
            turn += 1
            // Its audio is all there is since the old one ended.
            if spentSince != nil, let next, next.unit.audioStart != nil { takeOver(next) }
            dropNext()
            guard let current else { return }
            Self.note(current.unit)
            current.unit.stop()
            self.current = nil
        }
    }

    // MARK: - On `control`

    private func open(_ device: AudioObjectID, held: Bool = false, waitsForSound: Bool = false) throws -> any MicrophoneUnit {
        let unit = try microphones.open(device)
        let id = ObjectIdentifier(unit)
        let latency = unit.latency
        let handler = try makeHandler(unit.format)
        let since = microphones.now()
        do {
            try unit.start(held: held, waitsForSound: waitsForSound, blockFrames: blockFrames, onBuffer: { buffer, time in
                handler(buffer, time - latency)
            }, onEvent: { [weak self] event in
                self?.control.async { self?.handle(event, from: id) }
            })
        } catch {
            unit.stop()
            throw error
        }
        let milliseconds = Int((microphones.now() - since) * 1000)
        Self.log.notice("microphone started in \(milliseconds, privacy: .public) ms, \(unit.format.sampleRate, privacy: .public) Hz, \(unit.format.channelCount, privacy: .public) ch, latency \(latency, format: .fixed(precision: 3), privacy: .public) s")
        return unit
    }

    private func handle(_ event: MicrophoneEvent, from id: ObjectIdentifier) {
        guard let current else { return }
        // Only these two: one that was dropped can still have an event queued.
        let isCurrent = ObjectIdentifier(current.unit) == id
        guard isCurrent || next.map({ ObjectIdentifier($0.unit) == id }) ?? false else { return }
        // What the new one says may come from its being opened.
        if isCurrent { futileOpens = 0 }
        switch event {
        case .firstAudio:
            guard let next, ObjectIdentifier(next.unit) == id, next.unit.audioStart != nil else { return }
            takeOver(next)
        case .changed:
            look()
        case .serviceRestarted:
            spend()
            dropNext()
            isIdStale = true
            openPick()
        }
    }

    /// Is the open microphone still the right one? If not, the right one is opened.
    private func look() {
        guard let current else { return }
        if spentSince == nil, current.unit.change(followsDefault: current.followsDefault) == .keep {
            dropNext()   // what changed was taken back
            turn += 1
            tries = 0
            futileOpens = 0
            return
        }
        if !current.unit.stillCaptures { spend() }
        if isIdStale, next == nil { return openPick() }
        let newest = next ?? current
        switch newest.unit.change(followsDefault: newest.followsDefault) {
        case .keep:
            if next != nil { return }   // its first sound, or the timer, comes
            openNext(current.unit.device, followsDefault: current.followsDefault)
        case .reopen(let device):
            openNext(device, followsDefault: newest.followsDefault || device != newest.unit.device)
        case .giveUp:
            dropNext()
            lookAgain()
        }
    }

    private func openPick() {
        guard let device = microphones.find(pick) else { return lookAgain() }
        openNext(device.id, followsDefault: !device.isPick)
    }

    private func openNext(_ device: AudioObjectID, followsDefault: Bool) {
        dropNext()
        do {
            // While the old one works, the zeros of a waking headset are not worth ending it for.
            next = Open(unit: try open(device, held: true, waitsForSound: spentSince == nil), followsDefault: followsDefault)
            after(microphones.patience) { $0.judgeNext() }
        } catch {
            Self.log.error("the microphone changed and did not open: \(error.localizedDescription, privacy: .public)")
            tryAgain()
        }
    }

    /// No sound for `patience` seconds. One that sends zeros is taken: it is the
    /// one the user chose, and may be muted. One that sends nothing is dropped.
    private func judgeNext() {
        guard let next else { return look() }
        if next.unit.isDelivering { return takeOver(next) }
        dropNext()
        tryAgain()
    }

    /// After a new one that was no use. While the old one works, a few tries
    /// are enough until a device changes again.
    private func tryAgain() {
        futileOpens += 1
        guard spentSince != nil || futileOpens < Self.mostFutileOpens else {
            Self.log.notice("the new microphone brings nothing: staying with the old one")
            return
        }
        lookAgain()
    }

    private func lookAgain() {
        if let spentSince {
            let now = microphones.now()
            report(.silence(now - Self.silenceMargin))
            if now - spentSince >= microphones.patience {
                if let current { Self.note(current.unit) }
                current?.unit.stop()   // a dead microphone would still keep a headset in call mode
                if !wasLost {
                    wasLost = true
                    report(.lost("no microphone works"))
                }
            }
        }
        let delay = min(microphones.longestRetryDelay, microphones.retryDelay * pow(2, Double(min(tries, 8))))
        tries += 1
        after(delay) { $0.look() }
    }

    private func after(_ delay: Double, _ body: @escaping @Sendable (MicrophoneFeed) -> Void) {
        turn += 1
        let turn = turn
        control.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.turn == turn, self.current != nil else { return }
            body(self)
        }
    }

    /// The old microphone's last blocks, then the new one's from that moment on
    /// (in the time of the sound, so nothing is written twice).
    private func takeOver(_ new: Open) {
        guard let old = current?.unit else { return }
        old.mute()
        new.unit.release(after: old.audioEnd.map { $0 - old.latency + new.unit.latency })
        current = new
        next = nil
        spentSince = nil
        isIdStale = false
        tries = 0
        futileOpens = 0
        turn += 1
        Self.note(old)
        old.stop()
        Self.log.notice("the microphone changed: \(new.unit.format.sampleRate, privacy: .public) Hz, \(new.unit.format.channelCount, privacy: .public) ch")
        if wasLost {
            wasLost = false
            report(.back)
        }
    }

    private func spend() {
        guard let current, spentSince == nil else { return }
        current.unit.mute()
        spentSince = microphones.now()
        report(.quiet)
    }

    private func dropNext() {
        next?.unit.stop()
        next = nil
    }

    private static func note(_ unit: any MicrophoneUnit) {
        guard unit.droppedFrames > 0 || unit.failedRenders > 0 else { return }
        log.error("\(unit.droppedFrames, privacy: .public) frames dropped, \(unit.failedRenders, privacy: .public) reads failed")
    }
}

extension Microphones {
    /// Frames wait up to 20 s for a slow disk.
    static var forRecording: Microphones {
        var microphones = Microphones()
        microphones.open = { try InputUnit(device: $0, ringSeconds: 20) }
        return microphones
    }
}
