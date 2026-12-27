import Accelerate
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
/// render thread. Control calls come from one thread.
/// A unit is for one run: to use another device or format, open a new one.
/// Whatever holds a Bluetooth headset in call mode goes with `stop()`.
final class InputUnit: MicrophoneUnit {
    let device: AudioObjectID
    let format: AVAudioFormat
    let latency: Double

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

    /// How long the writer may stand still before frames are lost.
    private let ringSeconds: Double

    /// Opens `device` without starting it.
    init(device: AudioObjectID, ringSeconds: Double = 4) throws {
        self.ringSeconds = ringSeconds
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
        latency = InputDevices.inputLatency(of: device)
    }

    deinit { stop() }

    func start(
        held: Bool,
        waitsForSound: Bool,
        blockFrames: AVAudioFrameCount,
        onBuffer: @escaping InputRelay.Handler,
        onEvent: @escaping @Sendable (MicrophoneEvent) -> Void
    ) throws {
        guard context == nil, !stopped else { return }
        guard let relay = InputRelay(
            format: format, blockFrames: blockFrames, seconds: ringSeconds, held: held, waitsForSound: waitsForSound,
            onFirstAudio: { onEvent(.firstAudio) }, handler: onBuffer
        ),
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
            watch = DeviceWatch(device: device, unit: unit, onEvent: onEvent)
            try Self.check("start", AudioOutputUnitStart(unit))
        } catch {
            stop()
            throw error
        }
        // A headset can switch while it is being opened.
        if Signature(device) != signature { onEvent(.changed) }
    }

    func mute() { relay?.finish() }

    func release(after time: Double?) { relay?.release(after: time) }

    private var relay: InputRelay? { context?.takeUnretainedValue().relay }

    func stop() {
        guard !stopped else { return }
        stopped = true
        watch?.cancel()   // before our own stop, which must not count as a change
        watch = nil
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)   // no render call is left after this
        mute()
        context?.release()
        context = nil
    }

    var bufferStart: Double? { relay?.firstBuffer }
    var audioStart: Double? { relay?.span.start }
    var audioEnd: Double? { relay?.span.end }
    var firstSound: Double? { relay?.firstSound }
    var isDelivering: Bool { relay?.isRunning ?? false }
    var droppedFrames: Int { relay?.dropped ?? 0 }
    var failedRenders: Int { Int(context?.takeUnretainedValue().failures.value ?? 0) }

    // MARK: - Device changes

    func change(followsDefault: Bool) -> MicrophoneChange {
        .decide(
            open: device,
            isAlive: InputDevices.isAlive(device),
            isUnchanged: isRunning && Signature(device) == signature,
            followsDefault: followsDefault,
            defaultInput: InputDevices.defaultInputId()
        )
    }

    /// At another rate the unit's samples would be written at the wrong speed.
    var stillCaptures: Bool {
        isRunning && InputDevices.isAlive(device) && Signature(device)?.sampleRate == signature?.sampleRate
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

    private static func set<Value: BitwiseCopyable>(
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
    let failures = RenderCounter()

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
        guard status == noErr else {
            failures.add(1)
            return status
        }
        let hostTime = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : mach_absolute_time()
        relay.push(scratch, at: AVAudioTime.seconds(forHostTime: hostTime))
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
///
/// A relay can start `held`: it keeps what arrives and delivers nothing until
/// `release`, so that a second microphone runs before the first one ends. One
/// that `waitsForSound` leaves out the exact zeros before its first sound: a
/// Bluetooth headset nobody holds sends them until its link is up, 0.7 to 1.8 s
/// after the start (measured 2026-12-27).
final class InputRelay: @unchecked Sendable {
    /// A block and the host time of its first frame, in seconds.
    typealias Handler = @Sendable (AVAudioPCMBuffer, Double) -> Void

    /// Frames that followed each other without a hole. `reference` is a frame
    /// whose host time is known: the latest one, so a clock that drifts doesn't add up.
    private struct Stretch {
        var first: Int
        var reference: Int
        var time: Double
    }

    /// Room made up front: the render thread never allocates.
    private static let mostStretches = 256

    /// A buffer this much later than the end of the last one starts a new stretch.
    private static let hole = 0.02

    private let lock = OSAllocatedUnfairLock()
    private let queue: DispatchQueue
    private let source: any DispatchSourceUserDataAdd
    private let handler: Handler
    private let onFirstAudio: @Sendable () -> Void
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
    private var held: Bool
    private var releasedFrom: Double?
    private var announced = false
    private var fedSince: Double?
    /// The one being read first; more than one only while a hole waits in the ring.
    private var stretches: [Stretch] = []
    /// Where the next buffer belongs if nothing is missing before it.
    private var expected = 0.0
    private var sound: Double?
    private let waitsForSound: Bool
    private var start: Double?
    private var end: Double?
    private let sampleRate: Double

    init?(
        format: AVAudioFormat, blockFrames: AVAudioFrameCount, seconds: Double = 4,
        held: Bool = false, waitsForSound: Bool = false,
        queue: DispatchQueue = DispatchQueue(label: "dev.kleoth.microphone", qos: .userInteractive),
        onFirstAudio: @escaping @Sendable () -> Void = {}, handler: @escaping Handler
    ) {
        guard blockFrames > 0, format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else { return nil }
        self.block = block
        self.blockFrames = Int(blockFrames)
        self.handler = handler
        self.queue = queue
        self.held = held
        self.waitsForSound = waitsForSound
        self.onFirstAudio = onFirstAudio
        stretches.reserveCapacity(Self.mostStretches)
        sampleRate = format.sampleRate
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

    /// Render thread. `time` = the first frame's host time, in seconds; nil =
    /// right after the last one.
    func push(_ buffer: AVAudioPCMBuffer, at hostTime: Double? = nil) {
        guard let planes = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        lock.lock()
        guard !finished else { return lock.unlock() }
        let time = hostTime ?? end ?? 0
        if fedSince == nil { fedSince = time }
        if sound == nil, !Self.isZero(planes, channels: channels, frames: frames) { sound = time }
        if held, waitsForSound, sound == nil { return lock.unlock() }
        if start == nil { start = time }
        end = time + Double(frames) / sampleRate
        // `read` is ahead of `written` while released frames are still to be skipped.
        let count = min(frames, capacity - max(0, written - read))
        if count > 0 {
            if stretches.isEmpty || (abs(time - expected) > Self.hole && stretches.count < Self.mostStretches) {
                stretches.append(Stretch(first: written, reference: written, time: time))
                // Frames still to be skipped: a hole is some of them.
                if read > written, let releasedFrom { read = written + max(0, Int(((releasedFrom - time) * sampleRate).rounded())) }
            } else {
                stretches[stretches.count - 1].reference = written
                stretches[stretches.count - 1].time = time
            }
            // What didn't fit is a hole too.
            expected = count < frames ? -.infinity : time + Double(frames) / sampleRate
        }
        let position = written % capacity
        let first = min(count, capacity - position)
        for channel in 0..<channels {
            let ring = samples + channel * capacity
            (ring + position).update(from: planes[channel], count: first)
            ring.update(from: planes[channel] + first, count: count - first)
        }
        written += count
        lost += frames - count
        let isReady = held ? !announced : written - read >= blockFrames
        lock.unlock()
        if isReady { source.add(data: 1) }
    }

    private static func isZero(_ planes: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int) -> Bool {
        for channel in 0..<channels {
            var peak: Float = 0
            vDSP_maxmgv(planes[channel], 1, &peak, vDSP_Length(frames))
            if peak > 0 { return false }
        }
        return true
    }

    /// Lets a held relay deliver, from host time `time` on (nil = all it has):
    /// what came before, another microphone has written already.
    func release(after time: Double?) {
        lock.lock()
        if held {
            held = false
            if let time, let start, time > start {
                releasedFrom = time
                read = max(read, frame(at: time))
            }
        }
        lock.unlock()
        source.add(data: 1)
    }

    /// The frame heard at host second `time`, or the first one after it when
    /// that falls into a hole. Under the lock.
    private func frame(at time: Double) -> Int {
        var frame = read
        for (index, stretch) in stretches.enumerated() {
            frame = max(stretch.first, stretch.reference + Int(((time - stretch.time) * sampleRate).rounded()))
            if index + 1 < stretches.count, frame < stretches[index + 1].first { break }
        }
        return frame
    }

    /// Host times of the first frame taken and of the end of the last one.
    var span: (start: Double?, end: Double?) {
        lock.lock()
        defer { lock.unlock() }
        return (start, end)
    }

    /// Host time of the first buffer that wasn't all zeros.
    var firstSound: Double? {
        lock.lock()
        defer { lock.unlock() }
        return sound
    }

    /// Buffers come, if only zeros.
    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fedSince != nil
    }

    /// Host time of the first buffer, zeros or not.
    var firstBuffer: Double? {
        lock.lock()
        defer { lock.unlock() }
        return fedSince
    }

    /// Delivers everything pushed so far, the last short block included, and
    /// ignores what is pushed later. A held relay delivers nothing. Returns
    /// after the last delivery. Idempotent.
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
            if held {
                let isFirst = !announced && start != nil && !finished
                if isFirst { announced = true }
                lock.unlock()
                if isFirst { onFirstAudio() }
                return
            }
            while stretches.count > 1, stretches[1].first <= read { stretches.removeFirst() }
            // A block never reaches over a hole.
            let isCut = stretches.count > 1
            let count = min((isCut ? stretches[1].first : written) - read, blockFrames)
            guard count == blockFrames || ((all || isCut) && count > 0) else { return lock.unlock() }
            let stretch = stretches[0]
            let time = stretch.time + Double(read - stretch.reference) / sampleRate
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
            handler(block, time)
        }
    }
}

// MARK: - Listening for device changes

/// Listens to one device (alive, rate, channels), to its unit (running), to the
/// system input and to Core Audio itself, for as long as the unit runs.
/// Function-pointer listeners, as in `MicActivityMonitor`: the block kind can't
/// be removed from Swift.
private final class DeviceWatch {
    private final class Context: Sendable {
        let onEvent: @Sendable (MicrophoneEvent) -> Void
        init(_ onEvent: @escaping @Sendable (MicrophoneEvent) -> Void) { self.onEvent = onEvent }
    }

    private static let deviceProc: AudioObjectPropertyListenerProc = { _, count, addresses, context in
        guard let context else { return noErr }
        let restarted = (0..<Int(count)).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onEvent(restarted ? .serviceRestarted : .changed)
        return noErr
    }

    private static let unitProc: AudioUnitPropertyListenerProc = { context, _, _, _, _ in
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onEvent(.changed)
    }

    private let unit: AudioUnit
    private var context: Unmanaged<Context>?
    private var listening: [(object: AudioObjectID, address: AudioObjectPropertyAddress)] = []

    init(device: AudioObjectID, unit: AudioUnit, onEvent: @escaping @Sendable (MicrophoneEvent) -> Void) {
        self.unit = unit
        let context = Unmanaged.passRetained(Context(onEvent))
        self.context = context
        let system = AudioObjectID(kAudioObjectSystemObject)
        let wanted: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (device, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (device, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
            (system, kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal),
            (system, kAudioHardwarePropertyServiceRestarted, kAudioObjectPropertyScopeGlobal),
        ]
        for (object, selector, scope) in wanted {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectAddPropertyListener(object, &address, Self.deviceProc, context.toOpaque()) == noErr {
                listening.append((object, address))
            }
        }
        AudioUnitAddPropertyListener(unit, kAudioOutputUnitProperty_IsRunning, Self.unitProc, context.toOpaque())
    }

    deinit { cancel() }

    /// Before the unit is stopped or disposed.
    func cancel() {
        guard let context else { return }
        self.context = nil
        AudioUnitRemovePropertyListenerWithUserData(unit, kAudioOutputUnitProperty_IsRunning, Self.unitProc, context.toOpaque())
        for entry in listening {
            var address = entry.address
            AudioObjectRemovePropertyListener(entry.object, &address, Self.deviceProc, context.toOpaque())
        }
        listening = []
        // A call already inside a proc may still read the context.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { context.release() }
    }
}
