import AVFoundation
import CoreAudio
import Foundation
import KleothCapture

/// Press to first audio, for the dictation capture and for an AVAudioEngine.
///
/// The case it is for: a Bluetooth headset as input and output that another app
/// already holds in call mode. On macOS 27 an engine then waits 3 s for a mode
/// change that never comes. Without such an app, hold the microphone from a
/// second process first: `micopen 60 & sleep 5; micopen --start-times`.
/// A headset nobody holds sends buffers of zeros until its link is up, 0.7 to
/// 1.8 s after the start: "first sound" is the first buffer that isn't.
///
/// Rounds are 4 s apart. A headset comes out of call mode in about that time, so
/// one kind's first round can still show what the other kind left behind:
/// compare rounds of one kind (`--start-times 5 dictation`, then `… 5 engine`).
///
/// Prints kinds of devices, rates and times; no names, no audio.
@MainActor
enum StartTimes {
    /// `kind`: "dictation" or "engine"; nil = both, one after the other.
    static func run(rounds: Int, kind: String?) {
        print("system input \(describe(defaultDevice(kAudioHardwarePropertyDefaultInputDevice), kAudioObjectPropertyScopeInput))")
        print("system output \(describe(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice), kAudioObjectPropertyScopeOutput))")
        // The dictation's rounds first: an engine changes the headset's mode itself.
        if kind != "engine" {
            for round in 1...max(1, rounds) { report("dictation \(round)", dictation()) }
        }
        if kind != "dictation" {
            for round in 1...max(1, rounds) { report("engine    \(round)", engine()) }
        }
    }

    private struct Times {
        /// How long the start call kept its thread.
        var start: Double
        /// Call to the first captured sample; nil = none within 6 s.
        var firstAudio: Double?
        /// Call to the first block that isn't zeros, to about a block (0.13 s at 16 kHz).
        var firstSound: Double?
    }

    private static func report(_ name: String, _ times: Times?) {
        guard let times else { return print("\(name): did not start") }
        func text(_ time: Double?) -> String { time.map { "\(Int($0 * 1000)) ms" } ?? "none in 6 s" }
        let waited = times.start > 2.5 ? "   <- waited" : ""
        let during = rate(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))
        Thread.sleep(forTimeInterval: 4)
        let after = rate(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))
        print("\(name): start returned after \(Int(times.start * 1000)) ms, first audio after \(text(times.firstAudio)), first sound after about \(text(times.firstSound)); output at \(Int(during)) Hz, 4 s later \(Int(after)) Hz\(waited)")
        fflush(stdout)
    }

    private static func dictation() -> Times? {
        let capture = DictationCapture()
        defer { capture.cancel() }   // deletes the clip
        let clock = ContinuousClock()
        let pressed = clock.now
        do {
            try capture.start()
        } catch {
            print(error.localizedDescription)
            return nil
        }
        let start = seconds(pressed.duration(to: clock.now))
        let first = first(since: pressed, captured: { capture.capturedSeconds }, isSound: { capture.currentLevel > 0 })
        return Times(start: start, firstAudio: first.audio, firstSound: first.sound)
    }

    private static func engine() -> Times? {
        let clock = ContinuousClock()
        let pressed = clock.now
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        let captured = Captured()
        func open(_ format: AVAudioFormat) throws {
            try catchingObjCExceptions {
                input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
                    captured.add(buffer)
                }
            }
            engine.prepare()
            try engine.start()
        }
        do {
            try open(format)
        } catch {
            print(error.localizedDescription)
            return nil
        }
        let start = seconds(pressed.duration(to: clock.now))
        // A configuration change stops the engine: started again, as the app's are.
        let first = first(since: pressed, captured: { captured.seconds }, isSound: {
            if !engine.isRunning {
                input.removeTap(onBus: 0)
                let format = input.inputFormat(forBus: 0)
                if format.sampleRate > 0, format.channelCount > 0 { try? open(format) }
            }
            return captured.isSound
        })
        input.removeTap(onBus: 0)
        engine.stop()
        return Times(start: start, firstAudio: first.audio, firstSound: first.sound)
    }

    /// When the first block arrives, minus what it holds, and when the first
    /// one with a sound does.
    private static func first(
        since pressed: ContinuousClock.Instant, captured: () -> Double, isSound: () -> Bool
    ) -> (audio: Double?, sound: Double?) {
        let clock = ContinuousClock()
        var audio: Double?
        while true {
            let elapsed = seconds(pressed.duration(to: clock.now))
            let held = captured()
            if audio == nil, held > 0 { audio = max(0, elapsed - held) }
            if isSound() { return (audio, elapsed) }
            if elapsed > 6 { return (audio, nil) }
            // The run loop, not a sleep: Core Audio tells a command-line process about changes there.
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
        }
    }

    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0.0
        private var sound = false
        func add(_ buffer: AVAudioPCMBuffer) {
            let samples = buffer.floatChannelData.map { UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength)) }
            let hasSound = samples?.contains { $0 != 0 } ?? false
            lock.withLock {
                total += Double(buffer.frameLength) / buffer.format.sampleRate
                if hasSound { sound = true }
            }
        }
        var seconds: Double { lock.withLock { total } }
        var isSound: Bool { lock.withLock { sound } }
    }

    private static func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }

    // MARK: - Devices

    private static func read<Value: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: Value) -> Value {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return value
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
        read(AudioObjectID(kAudioObjectSystemObject), selector, AudioObjectID(0))
    }

    private static func rate(_ device: AudioObjectID) -> Double {
        read(device, kAudioDevicePropertyNominalSampleRate, 0.0)
    }

    private static func describe(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> String {
        guard device != 0 else { return "none" }
        let transport = read(device, kAudioDevicePropertyTransportType, UInt32(0))
        let kind = switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
        case kAudioDeviceTransportTypeUSB: "USB"
        case kAudioDeviceTransportTypeAggregate: "aggregate"
        case kAudioDeviceTransportTypeVirtual: "virtual"
        default: "other"
        }
        let used = read(device, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) != 0
        return "\(device): \(kind), \(Int(rate(device))) Hz, \(used ? "in use" : "not in use")"
    }
}
