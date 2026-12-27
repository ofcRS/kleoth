import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

/// One microphone opened directly: an AUHAL unit bound to that device, with
/// its output side off.
///
/// Why not `AVAudioEngine`: an engine binds the default OUTPUT device as well,
/// and when input and output are both Bluetooth it switches the output to call
/// mode itself and (macOS 27) waits up to 3 s, on the calling thread's time,
/// for the format to change. A headset another app already holds in call mode
/// never changes, so every start took 3 s and a push-to-talk dictation was over
/// before the microphone opened (2026-12-27). A plain unit has no output device
/// and no such step; macOS puts the headset into call mode when the input runs.
///
/// Buffers arrive in the device's own rate and channel count, Float32
/// non-interleaved, on a queue of the unit's own (``InputRelay``), never on the
/// render thread. Control calls (`start`, `mute`, `stop`) come from one thread.
/// A unit is for one run: to use another device or format, open a new one.
/// Whatever holds a Bluetooth headset in call mode goes with `stop()`.
final class InputUnit {
    let device: AudioObjectID
    /// What `start` delivers.
    let format: AVAudioFormat

    private let unit: AudioUnit
    /// The device's rate and channels as they were when this unit was opened.
    private let signature: Signature?
    private var context: Unmanaged<RenderContext>?
    private var watch: DeviceWatch?
    private var stopped = false

    private struct Signature: Equatable {
        var sampleRate: Double
        var channels: Int

        init?(_ device: AudioObjectID) {
            guard let rate = InputDevices.sampleRate(of: device) else { return nil }
            sampleRate = rate
            channels = InputDevices.inputChannelCount(device)
        }
    }

    /// The most frames one render call may bring; a device's buffer is
    /// usually 512.
    private static let maximumFrames: UInt32 = 8192

    /// Opens `device` without starting it.
    init(device: AudioObjectID) throws {
        // Before the unit reads its format: a change from here on is noticed.
        let signature = Signature(device)
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw InputUnitError(step: "find", status: kAudioUnitErr_InvalidElement)
        }
        try Self.check("create", AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else { throw InputUnitError(step: "create", status: kAudioUnitErr_FailedInitialization) }
        do {
            // Input on (element 1), output off (element 0), and only then the device.
            try Self.set(unit, "input", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
            try Self.set(unit, "output", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
            try Self.set(unit, "device", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)

            var hardware = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check("format", AudioUnitGetProperty(
                unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size
            ))
            guard let format = Self.clientFormat(
                sampleRate: hardware.mSampleRate, channels: Int(hardware.mChannelsPerFrame)
            ) else { throw DictationCaptureError.noInputDevice }
            // The device's own rate: an AUHAL input never resamples.
            try Self.set(unit, "client format", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, format.streamDescription.pointee)
            try Self.set(unit, "buffer size", kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, Self.maximumFrames)
            self.format = format
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
        self.unit = unit
        self.device = device
        self.signature = signature
    }

    deinit { stop() }

    /// Starts the microphone. `onBuffer` gets blocks of `blockFrames` on the
    /// unit's queue, and the rest at `mute`/`stop`; a block is valid only
    /// inside the call. `onChange` is called on a Core Audio thread when this
    /// device, its format or the system input may have changed: ask ``change(followsDefault:)``.
    func start(
        blockFrames: AVAudioFrameCount,
        onBuffer: @escaping InputRelay.Handler,
        onChange: @escaping @Sendable () -> Void
    ) throws {
        guard context == nil, !stopped else { return }
        guard let relay = InputRelay(format: format, blockFrames: blockFrames, handler: onBuffer),
              let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.maximumFrames)
        else { throw ChannelAudio.AudioError.bufferAllocationFailed }
        // Released in `stop`, once the unit that uses it is gone.
        let context = Unmanaged.passRetained(RenderContext(unit: unit, scratch: scratch, relay: relay))
        self.context = context
        do {
            try Self.set(
                unit, "callback", kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                AURenderCallbackStruct(inputProc: inputUnitCallback, inputProcRefCon: context.toOpaque())
            )
            try Self.check("initialize", AudioUnitInitialize(unit))
            watch = DeviceWatch(device: device, onChange: onChange)
            try Self.check("start", AudioOutputUnitStart(unit))
        } catch {
            stop()
            throw error
        }
        // A headset can switch while it is being opened.
        if Signature(device) != signature { onChange() }
    }

    /// Delivers what was captured and nothing after it, with the device still
    /// running: a successor on the same headset can start before this one lets
    /// go, so the headset never leaves call mode in between.
    func mute() {
        context?.takeUnretainedValue().relay.finish()
    }

    /// Stops and frees the unit, and delivers what was captured. No buffer
    /// arrives after it returns. Idempotent.
    func stop() {
        guard !stopped else { return }
        stopped = true
        watch?.cancel()
        watch = nil
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)   // no render call is left after this
        mute()
        context?.release()
        context = nil
    }

    /// Frames lost because the writer stood still for seconds.
    var droppedFrames: Int { context?.takeUnretainedValue().relay.dropped ?? 0 }

    // MARK: - Device changes

    /// What a capture does after `onChange`.
    enum Change: Equatable {
        case keep
        case reopen(AudioObjectID)
        case giveUp

        /// A capture on the system input follows it; one on a picked
        /// microphone stays there until the microphone goes away.
        static func decide(
            open: AudioObjectID, isAlive: Bool, isUnchanged: Bool, followsDefault: Bool, defaultInput: AudioObjectID?
        ) -> Change {
            let target = followsDefault || !isAlive ? defaultInput : open
            guard let target, target != open else {
                guard isAlive else { return .giveUp }
                return isUnchanged ? .keep : .reopen(open)
            }
            return .reopen(target)
        }
    }

    func change(followsDefault: Bool) -> Change {
        .decide(
            open: device,
            isAlive: InputDevices.isAlive(device),
            isUnchanged: isRunning && Signature(device) == signature,
            followsDefault: followsDefault,
            defaultInput: InputDevices.defaultInputId()
        )
    }

    private var isRunning: Bool {
        guard !stopped else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size)
        return status == noErr && running != 0
    }

    // MARK: - Plumbing

    /// Float32, non-interleaved, at the device's rate and channel count; nil
    /// for a device with no usable input.
    static func clientFormat(sampleRate: Double, channels: Int) -> AVAudioFormat? {
        guard sampleRate > 0, channels > 0 else { return nil }
        // Past two channels a format needs a layout; `MonoDownmix` averages them anyway.
        if channels > 2 {
            guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) else { return nil }
            return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: layout)
        }
        return AudioFormat.pcmFloat32(sampleRate: sampleRate, channels: channels)
    }

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw InputUnitError(step: step, status: status) }
    }

    private static func set<Value>(
        _ unit: AudioUnit, _ step: String, _ property: AudioUnitPropertyID,
        _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: Value
    ) throws {
        var value = value
        try check(step, AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<Value>.size)))
    }
}

/// A step of opening a microphone that Core Audio refused.
struct InputUnitError: Error, LocalizedError {
    let step: String
    let status: OSStatus

    var errorDescription: String? { "Core Audio error \(status) at \(step)" }
}

// MARK: - The render thread

/// What the render callback works with. `@unchecked Sendable`: only the render
/// thread uses `scratch`, and the unit is gone before the context is.
private final class RenderContext: @unchecked Sendable {
    let unit: AudioUnit
    let scratch: AVAudioPCMBuffer
    let relay: InputRelay

    init(unit: AudioUnit, scratch: AVAudioPCMBuffer, relay: InputRelay) {
        self.unit = unit
        self.scratch = scratch
        self.relay = relay
    }

    /// No allocation and no file: one render into `scratch`, one copy.
    func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard frames <= scratch.frameCapacity else { return kAudioUnitErr_TooManyFramesToProcess }
        scratch.frameLength = frames
        let status = AudioUnitRender(unit, flags, time, 1, frames, scratch.mutableAudioBufferList)
        if status == noErr { relay.push(scratch) }
        return status
    }
}

private let inputUnitCallback: AURenderCallback = { context, flags, time, _, frames, _ in
    Unmanaged<RenderContext>.fromOpaque(context).takeUnretainedValue().render(flags, time, frames)
}

/// Carries a microphone's buffers from the render thread to a queue where a
/// file may be written, in blocks of one size (the pill's meter reads a block).
///
/// The render thread copies into a ring under an unfair lock the queue holds
/// only for a copy as short; a writer that stands still for longer than the
/// ring makes `push` drop, never wait.
final class InputRelay: @unchecked Sendable {
    typealias Handler = @Sendable (AVAudioPCMBuffer) -> Void

    private let lock = OSAllocatedUnfairLock()
    private let queue = DispatchQueue(label: "dev.kleoth.microphone", qos: .userInteractive)
    private let source: any DispatchSourceUserDataAdd
    private let handler: Handler
    /// Reused for every delivery; only the queue touches it.
    private let block: AVAudioPCMBuffer
    private let blockFrames: Int
    private let channels: Int
    /// Frames a channel; channel c starts at `c * capacity`.
    private let capacity: Int
    private let samples: UnsafeMutablePointer<Float>
    // Under the lock. Frames since the start: `written - read` are waiting.
    private var written = 0
    private var read = 0
    private var lost = 0
    private var finished = false

    init?(format: AVAudioFormat, blockFrames: AVAudioFrameCount, seconds: Double = 4, handler: @escaping Handler) {
        guard blockFrames > 0, format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else { return nil }
        self.block = block
        self.blockFrames = Int(blockFrames)
        self.handler = handler
        channels = Int(format.channelCount)
        capacity = max(Int(format.sampleRate * seconds), Int(blockFrames) * 2)
        samples = .allocate(capacity: channels * capacity)
        samples.initialize(repeating: 0, count: channels * capacity)
        source = DispatchSource.makeUserDataAddSource(queue: queue)
        source.setEventHandler { [weak self] in self?.deliver(all: false) }
        source.activate()
    }

    deinit {
        source.cancel()
        samples.deallocate()
    }

    /// Render thread.
    func push(_ buffer: AVAudioPCMBuffer) {
        guard let planes = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        lock.lock()
        guard !finished else { return lock.unlock() }
        let count = min(frames, capacity - (written - read))
        let position = written % capacity
        let first = min(count, capacity - position)
        for channel in 0..<channels {
            let ring = samples + channel * capacity
            (ring + position).update(from: planes[channel], count: first)
            ring.update(from: planes[channel] + first, count: count - first)
        }
        written += count
        lost += frames - count
        let isBlockReady = written - read >= blockFrames
        lock.unlock()
        if isBlockReady { source.add(data: 1) }
    }

    /// Delivers everything pushed so far, the last short block included, and
    /// ignores what is pushed later. Returns after the last delivery. Idempotent.
    func finish() {
        lock.lock()
        finished = true
        lock.unlock()
        source.cancel()
        queue.sync { deliver(all: true) }
    }

    /// Frames that found the ring full.
    var dropped: Int {
        lock.lock()
        defer { lock.unlock() }
        return lost
    }

    /// The queue only.
    private func deliver(all: Bool) {
        guard let planes = block.floatChannelData else { return }
        while true {
            lock.lock()
            let count = min(written - read, blockFrames)
            guard count == blockFrames || (all && count > 0) else { return lock.unlock() }
            let position = read % capacity
            let first = min(count, capacity - position)
            for channel in 0..<channels {
                let ring = samples + channel * capacity
                planes[channel].update(from: ring + position, count: first)
                (planes[channel] + first).update(from: ring, count: count - first)
            }
            read += count
            lock.unlock()
            block.frameLength = AVAudioFrameCount(count)
            handler(block)
        }
    }
}

// MARK: - Listening for device changes

/// Listens to one device (alive, rate, channels) and to the system input, for
/// as long as a unit runs. Function-pointer listeners, as in
/// `MicActivityMonitor`: the block kind can't be removed from Swift.
private final class DeviceWatch {
    private final class Context: Sendable {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }

    private static let proc: AudioObjectPropertyListenerProc = { _, _, _, context in
        guard let context else { return noErr }
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onChange()
        return noErr
    }

    private var context: Unmanaged<Context>?
    private var listening: [(object: AudioObjectID, address: AudioObjectPropertyAddress)] = []

    init(device: AudioObjectID, onChange: @escaping @Sendable () -> Void) {
        let context = Unmanaged.passRetained(Context(onChange))
        self.context = context
        let wanted: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (device, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
            (AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal),
        ]
        for (object, selector, scope) in wanted {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectAddPropertyListener(object, &address, Self.proc, context.toOpaque()) == noErr {
                listening.append((object, address))
            }
        }
    }

    deinit { cancel() }

    func cancel() {
        guard let context else { return }
        self.context = nil
        for var (object, address) in listening {
            AudioObjectRemovePropertyListener(object, &address, Self.proc, context.toOpaque())
        }
        listening = []
        // A call already inside the proc may still read the context.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { context.release() }
    }
}
