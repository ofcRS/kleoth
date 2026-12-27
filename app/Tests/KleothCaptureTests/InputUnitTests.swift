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
        let relay = try #require(InputRelay(format: format, blockFrames: 2048, seconds: 0.25) { heard.take($0) })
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
        let relay = try #require(InputRelay(format: format, blockFrames: 2048) { heard.take($0) })
        relay.push(try ramp(format, start: 0, frames: 512))
        relay.finish()
        relay.finish()
        #expect(heard.blocks == [512])
    }

    /// A writer that stands still never blocks the render thread: what doesn't
    /// fit is dropped and counted, and what was taken is still in order.
    @Test func aStalledWriterDropsInsteadOfBlocking() throws {
        let format = try #require(InputUnit.clientFormat(sampleRate: Self.rate, channels: 1))
        let gate = DispatchSemaphore(value: 0)
        let heard = Heard()
        let relay = try #require(InputRelay(format: format, blockFrames: 100, seconds: 0.01) { buffer in
            gate.wait()
            gate.signal()
            heard.take(buffer)
        })
        for index in 0..<10 { relay.push(try ramp(format, start: index * 100, frames: 100)) }
        gate.signal()
        relay.finish()
        let samples = try #require(heard.planes.first)
        #expect(relay.dropped > 0)
        #expect(samples.count + relay.dropped == 1000)
        #expect(samples == (0..<samples.count).map(Float.init))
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
            let relay = try #require(InputRelay(format: format, blockFrames: 2048) { buffer in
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
    ) -> InputUnit.Change {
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
