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
///
/// Prints kinds of devices, rates and times; no names, no audio.
@MainActor
enum StartTimes {
    static func run(rounds: Int) {
        print("system input \(describe(defaultDevice(kAudioHardwarePropertyDefaultInputDevice), kAudioObjectPropertyScopeInput))")
        print("system output \(describe(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice), kAudioObjectPropertyScopeOutput))")
        // The dictation's rounds first: an engine changes the headset's mode itself.
        for round in 1...max(1, rounds) { report("dictation \(round)", dictation()) }
        for round in 1...max(1, rounds) { report("engine    \(round)", engine()) }
    }

    private struct Times {
        /// How long the start call kept its thread.
        var start: Double
        /// Call to the first captured sample; nil = none within 6 s.
        var firstAudio: Double?
    }

    private static func report(_ name: String, _ times: Times?) {
        guard let times else { return print("\(name): did not start") }
        let audio = times.firstAudio.map { "\(Int($0 * 1000)) ms" } ?? "none in 6 s"
        let waited = times.start > 2.5 ? "   <- waited" : ""
        let during = rate(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))
        Thread.sleep(forTimeInterval: 3)
        let after = rate(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))
        print("\(name): start returned after \(Int(times.start * 1000)) ms, first audio after \(audio); output at \(Int(during)) Hz, 3 s later \(Int(after)) Hz\(waited)")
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
        return Times(start: start, firstAudio: firstAudio(since: pressed) { capture.capturedSeconds })
    }

    private static func engine() -> Times? {
        let clock = ContinuousClock()
        let pressed = clock.now
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        let captured = Captured()
        do {
            try catchingObjCExceptions {
                input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
                    captured.add(Double(buffer.frameLength) / buffer.format.sampleRate)
                }
            }
            engine.prepare()
            try engine.start()
        } catch {
            print(error.localizedDescription)
            return nil
        }
        let start = seconds(pressed.duration(to: clock.now))
        let first = firstAudio(since: pressed) { captured.seconds }
        input.removeTap(onBus: 0)
        engine.stop()
        return Times(start: start, firstAudio: first)
    }

    /// When the first block arrives, minus what it holds.
    private static func firstAudio(since pressed: ContinuousClock.Instant, captured: () -> Double) -> Double? {
        let clock = ContinuousClock()
        while true {
            let elapsed = seconds(pressed.duration(to: clock.now))
            let held = captured()
            if held > 0 { return max(0, elapsed - held) }
            if elapsed > 6 { return nil }
            // The run loop, not a sleep: Core Audio tells a command-line process about changes there.
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
        }
    }

    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0.0
        func add(_ seconds: Double) { lock.withLock { total += seconds } }
        var seconds: Double { lock.withLock { total } }
    }

    private static func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }

    // MARK: - Devices

    private static func read<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: Value) -> Value {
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
