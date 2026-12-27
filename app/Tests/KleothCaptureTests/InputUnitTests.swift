import AVFoundation
import Foundation
import os
import Testing
@testable import KleothCapture

/// The parts of a dictation's microphone that need no microphone: how what the
/// render thread hands over reaches the file, and what a device change does.
@Suite struct InputUnitTests {
    private static let rate = 48_000.0

    /// `frames` samples counting up from `start`, plus 0.25 a channel.
    private func ramp(_ format: AVAudioFormat, start: Int, frames: Int) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1))))
        buffer.frameLength = AVAudioFrameCount(frames)
        let planes = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<frames { planes[channel][frame] = Float(start + frame) + Float(channel) * 0.25 }
        }
        return buffer
    }

    /// Every block a relay delivered, per channel.
    private final class Heard: Sendable {
        private let state = OSAllocatedUnfairLock<(planes: [[Float]], blocks: [Int])>(initialState: ([], []))
        func take(_ buffer: AVAudioPCMBuffer) {
            let count = Int(buffer.frameLength)
            let planes = (0..<Int(buffer.format.channelCount)).map {
                Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: count))
            }
            state.withLock { state in
                if state.planes.isEmpty { state.planes = planes.map { _ in [] } }
                for (index, plane) in planes.enumerated() { state.planes[index] += plane }
                state.blocks.append(count)
            }
        }
        var planes: [[Float]] { state.withLock { $0.planes } }
        var count: Int { state.withLock { $0.planes.first?.count ?? 0 } }
        var blocks: [Int] { state.withLock { $0.blocks } }
    }

    // MARK: - The relay

    /// Slices of a size the block size doesn't divide, several times around
    /// the ring: every sample once, in order, the tail included.
    @Test(arguments: [1, 2, 3])
    func everySampleArrivesOnceAndInOrder(channels: Int) throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: channels))
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 2048, seconds: 0.25) { buffer, _ in heard.take(buffer) })
        var sent = 0
        while sent < 100_000 {
            relay.push(try ramp(format, start: sent, frames: 471))
            sent += 471
            // The queue keeps up, as with a device: the ring holds 12,000.
            let deadline = Date().addingTimeInterval(10)
            while sent - heard.count >= 2048, Date() < deadline { Thread.sleep(forTimeInterval: 0.0002) }
        }
        relay.finish()
        #expect(relay.dropped == 0)
        #expect(heard.planes.count == channels)
        for channel in 0..<channels {
            #expect(heard.planes[channel] == (0..<sent).map { Float($0) + Float(channel) * 0.25 })
        }
        // Whole blocks, as an engine's tap gave them (the meter reads one), then the rest.
        #expect(heard.blocks.dropLast().allSatisfy { $0 == 2048 })
        #expect(heard.blocks.last == sent % 2048)
    }

    /// A clip shorter than one block is delivered by `finish`.
    @Test func finishDeliversWhatIsLeft() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: 16_000, channels: 1))
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 2048) { buffer, _ in heard.take(buffer) })
        relay.push(try ramp(format, start: 0, frames: 512))
        relay.finish()
        relay.finish()
        #expect(heard.blocks == [512])
    }

    /// A writer that stands still never blocks the render thread: what doesn't
    /// fit is dropped and counted, and what was taken is still in order.
    @Test(arguments: [false, true])
    func aStalledWriterDropsInsteadOfBlocking(queueWakesLate: Bool) throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let heard = Heard()
        let queue = DispatchQueue(label: "test.relay")
        if queueWakesLate { queue.async { Thread.sleep(forTimeInterval: 0.02) } }
        // The ring holds 480 frames.
        let relay = try #require(InputRelay(format: format, blockFrames: 100, seconds: 0.01, queue: queue) { buffer, _ in
            entered.signal()
            gate.wait()
            gate.signal()
            heard.take(buffer)
        })
        // Only once the writer holds the first block does it stand still:
        // from here on nothing leaves the ring.
        relay.push(try ramp(format, start: 0, frames: 100))
        #expect(entered.wait(timeout: .now() + 10) == .success)
        for index in 1..<10 { relay.push(try ramp(format, start: index * 100, frames: 100)) }
        #expect(relay.dropped == 420)
        gate.signal()
        relay.finish()
        #expect(heard.planes.first == (0..<580).map(Float.init))
    }

    // MARK: - A held relay

    /// The second microphone's audio from the moment the first one ended, to
    /// the frame, also when that moment is still to come for its ring.
    @Test(arguments: [0, 300, 1000, 2500])
    func releaseSkipsWhatTheOtherMicrophoneHas(skipped: Int) throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 2))
        let heard = Heard()
        let first = OSAllocatedUnfairLock(initialState: 0)
        let relay = try #require(InputRelay(
            format: format, blockFrames: 512, held: true, onFirstAudio: { first.withLock { $0 += 1 } }
        ) { buffer, _ in heard.take(buffer) })
        let start = 5000.0
        for index in 0..<2 { relay.push(try ramp(format, start: index * 1000, frames: 1000), at: start + Double(index * 1000) / Self.rate) }
        #expect(heard.count == 0)
        relay.release(after: start + Double(skipped) / Self.rate)
        for index in 2..<5 { relay.push(try ramp(format, start: index * 1000, frames: 1000), at: start + Double(index * 1000) / Self.rate) }
        relay.finish()
        #expect(heard.planes.first == (skipped..<5000).map(Float.init))
        #expect(first.withLock { $0 } <= 1)
        #expect(relay.dropped == 0)
        #expect(relay.span.start == start)
        #expect(abs((relay.span.end ?? 0) - start - 5000 / Self.rate) < 1e-6)
    }

    /// A later start than the other's end: a gap, nothing to skip.
    @Test func releaseAfterAGapKeepsEverything() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 512, held: true) { buffer, _ in heard.take(buffer) })
        relay.push(try ramp(format, start: 0, frames: 600), at: 10)
        relay.release(after: 9.5)
        relay.finish()
        #expect(heard.count == 600)
    }

    /// Two stretches of 0.1 s with half a second of nothing between, released
    /// inside the first, in the hole, inside the second, and after both, the
    /// hole known at the release or not: a hole is no sound to skip.
    @Test(arguments: [(0.05, 2400), (0.3, 4800), (0.65, 7200), (0.6, 4800)], [true, false])
    func aHoleInTheHeldAudioIsNotSkippedAsSound(release: (after: Double, first: Int), holeIsHeld: Bool) throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 512, held: true) { buffer, _ in heard.take(buffer) })
        relay.push(try ramp(format, start: 0, frames: 4800), at: 10)
        if holeIsHeld { relay.push(try ramp(format, start: 4800, frames: 4800), at: 10.6) }
        relay.release(after: 10 + release.after)
        if !holeIsHeld { relay.push(try ramp(format, start: 4800, frames: 4800), at: 10.6) }
        relay.push(try ramp(format, start: 9600, frames: 4800), at: 10.7)
        relay.finish()
        #expect(heard.planes.first == (release.first..<14_400).map(Float.init))
    }

    /// Zeros before the first sound: left out only by one that waits for it.
    @Test(arguments: [true, false])
    func theFirstSoundIsNotTheFirstBuffer(waits: Bool) throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let zeros = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600))
        zeros.frameLength = 600
        let relay = try #require(InputRelay(format: format, blockFrames: 512, held: true, waitsForSound: waits) { _, _ in })
        relay.push(zeros, at: 10)
        #expect(relay.firstSound == nil && relay.isRunning)
        #expect(relay.span.start == (waits ? nil : 10))
        relay.push(try ramp(format, start: 1, frames: 600), at: 11)
        relay.push(zeros, at: 12)
        #expect(relay.firstSound == 11)
        #expect(relay.span.start == (waits ? 11 : 10))
        relay.finish()
    }

    @Test func aHeldRelayThatIsNeverReleasedDeliversNothing() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 512, held: true) { buffer, _ in heard.take(buffer) })
        relay.push(try ramp(format, start: 0, frames: 5000), at: 1)
        relay.finish()
        #expect(heard.count == 0)
    }

    /// A block never reaches over a hole, and says when its first frame was heard.
    @Test func blocksCarryTheirTimeAcrossAHole() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let blocks = OSAllocatedUnfairLock<[(first: Float, frames: Int, time: Double)]>(initialState: [])
        let relay = try #require(InputRelay(format: format, blockFrames: 512) { buffer, time in
            let first = buffer.floatChannelData![0][0], frames = Int(buffer.frameLength)
            blocks.withLock { $0.append((first, frames, time)) }
        })
        // 1,200 frames from 10 s on, a second of nothing, 600 more; then the clock is 5 ms off, which is no hole.
        for index in 0..<2 { relay.push(try ramp(format, start: index * 600, frames: 600), at: 10 + Double(index * 600) / Self.rate) }
        relay.push(try ramp(format, start: 1200, frames: 600), at: 11.025)
        relay.push(try ramp(format, start: 1800, frames: 600), at: 11.0425)
        relay.finish()
        let heard = blocks.withLock { $0 }
        #expect(heard.map(\.frames) == [512, 512, 176, 512, 512, 176])
        #expect(heard.map(\.first) == [0, 512, 1024, 1200, 1712, 2224])
        for (block, time) in zip(heard, [10, 10 + 512 / Self.rate, 10 + 1024 / Self.rate]) { #expect(abs(block.time - time) < 1e-6) }
        // Up to 5 ms after the first reference: the latest one counts.
        #expect(heard[3].time > 11.02 && heard[3].time < 11.035)
        #expect(abs(heard[5].time - (11.0425 + 424 / Self.rate)) < 1e-6)
    }

    /// The whole path but the device: a wide microphone into a mono AAC file.
    @Test func aWideMicrophoneReachesTheFile() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: 44_100, channels: 3))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-input-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AudioFormat.openAACFile(at: url, sampleRate: 44_100, channels: 3)
            let writer = try #require(TapWriter(file: file, sourceFormat: format, bufferSize: 2048))
            let failed = RenderFlag()
            let relay = try #require(InputRelay(format: format, blockFrames: 2048) { buffer, _ in
                do { _ = try writer.write(buffer) } catch { failed.raise() }
            })
            for index in 0..<100 {
                let buffer = try ramp(format, start: 0, frames: 441)
                for channel in 0..<3 {
                    for frame in 0..<441 {
                        buffer.floatChannelData![channel][frame] = 0.5 * sinf(2 * .pi * 440 * Float(index * 441 + frame) / 44_100)
                    }
                }
                relay.push(buffer)
            }
            relay.finish()
            #expect(!failed.isRaised)
        }
        let read = try AVAudioFile(forReading: url)
        #expect(read.processingFormat.channelCount == 1)
        #expect(read.length >= 44_100)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length)))
        try read.read(into: buffer)
        let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
        #expect(peak > 0.4)
    }

    // MARK: - Formats

    @Test func theClientFormatIsTheDevicesOwn() throws {
        for (rate, channels) in [(16_000.0, 1), (24_000, 1), (48_000, 2), (44_100, 3), (48_000, 8)] {
            let format = try #require(InputUnit.clientFormat(sampleRate: rate, channels: channels))
            #expect(format.sampleRate == rate && Int(format.channelCount) == channels)
            #expect(format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved)
        }
        #expect(InputUnit.clientFormat(sampleRate: 0, channels: 1) == nil)
        #expect(InputUnit.clientFormat(sampleRate: 48_000, channels: 0) == nil)
    }

    // MARK: - Device changes

    private func change(
        open: UInt32 = 1, alive: Bool = true, unchanged: Bool = true, followsDefault: Bool = true, defaultInput: UInt32? = 1
    ) -> MicrophoneChange {
        .decide(open: open, isAlive: alive, isUnchanged: unchanged, followsDefault: followsDefault, defaultInput: defaultInput)
    }

    /// A headset settling into call mode at the format it was opened with.
    @Test func nothingChangedKeepsTheMicrophoneOpen() {
        #expect(change() == .keep)
        #expect(change(followsDefault: false, defaultInput: 2) == .keep)   // the picked one, whatever the system input is
        #expect(change(defaultInput: nil) == .keep)                        // no default to follow, ours still works
    }

    @Test func aNewFormatOpensTheSameMicrophoneAgain() {
        #expect(change(unchanged: false) == .reopen(1))
        #expect(change(unchanged: false, followsDefault: false, defaultInput: 2) == .reopen(1))
    }

    @Test func automaticFollowsTheSystemInput() {
        #expect(change(defaultInput: 2) == .reopen(2))
        #expect(change(alive: false, defaultInput: 2) == .reopen(2))
    }

    @Test func aPickedMicrophoneThatGoesAwayFallsBackToTheSystemInput() {
        #expect(change(alive: false, followsDefault: false, defaultInput: 2) == .reopen(2))
    }

    @Test func noMicrophoneLeftEndsTheClip() {
        #expect(change(alive: false, defaultInput: nil) == .giveUp)
        #expect(change(alive: false, defaultInput: 1) == .giveUp)   // the default not moved yet: still the dead one
        #expect(change(alive: false, followsDefault: false, defaultInput: nil) == .giveUp)
    }
}
