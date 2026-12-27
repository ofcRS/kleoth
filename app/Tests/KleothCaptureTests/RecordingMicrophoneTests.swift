import AVFoundation
import Foundation
import KleothCore
import os
import Testing
@testable import KleothCapture

/// The microphone of meetings and screen recordings over devices fed by hand
/// (docs/plans/2026-12-27-recording-microphone.md): both sides of a meeting on
/// one time line, whatever the microphone does.
@Suite struct RecordingMicrophoneTests {
    private struct Refused: Error {}

    // MARK: - Helpers

    private func until(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<4000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(condition(), what)
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(40)) }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-recording-mic-\(UUID().uuidString)")
            .appendingPathComponent("meeting-2026-12-27-101500")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The other side as `SystemAudioTap` writes it: 48 kHz, interleaved.
    private final class SystemLane {
        let lane: LaneRecording
        init(_ url: URL, anchor: Double, tail: LaneTail? = nil, now: @escaping () -> Double) throws {
            let file = try AVAudioFile(
                forWriting: url, settings: AudioFormat.aacSettings(sampleRate: 48_000, channels: 2),
                commonFormat: .pcmFormatFloat32, interleaved: true
            )
            lane = LaneRecording(file: file, anchor: anchor, tail: tail, now: now)
        }

        /// 10 ms buffers from `from` to `to`; a tone inside `tones`, else zeros.
        func hears(from: Double, to: Double, tones: [ClosedRange<Double>] = []) {
            let format = lane.file.processingFormat
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
            buffer.frameLength = 480
            for index in 0..<Int(((to - from) * 100).rounded()) {
                let time = from + Double(index) / 100
                let sounds = tones.contains { $0.contains(time + 0.005) }
                for frame in 0..<960 { buffer.floatChannelData![0][frame] = sounds ? 0.5 * sinf(Float(frame / 2) * 0.13 + 0.1) : 0 }
                lane.append(at: time, seconds: 0.01) { try lane.file.write(from: buffer); return 480 }
            }
        }
    }

    /// A meeting's two lanes: the real microphone lane over fakes, and the other side.
    private final class Lanes: RecorderLanes {
        let mic: MicCapture
        let mac: FakeMac
        private(set) var system: SystemLane?
        init(_ mac: FakeMac) { self.mac = mac; mic = MicCapture(microphones: mac.microphones()) }
        var levels: AudioLevels { .zero }
        var micWriteFailed: Bool { mic.didEncounterWriteFailure }
        var micFramesWritten: Int64 { mic.framesWritten }
        private(set) var systemFramesWritten: Int64 = 0
        /// The fakes' clock runs from 100; the recorder's anchor is real time.
        static let anchor = 100.0
        func startSystem(writingTo url: URL, anchor: Double, tail: LaneTail?) throws {
            system = try SystemLane(url, anchor: Self.anchor, now: { [mac] in mac.now })
        }
        func startMic(writingTo url: URL, anchor: Double, inputDeviceId: String?, tail: LaneTail?) throws {
            try mic.start(writingTo: url, anchor: Self.anchor)
        }
        func stopMic() { mic.stop() }
        func stopSystem() {
            system?.lane.close()
            systemFramesWritten = system?.lane.framesWritten ?? 0
            system = nil
        }
    }

    /// Seconds at which each stretch of sound begins in `channel` of a file.
    private func onsets(_ url: URL, channel: Int = 0) throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength))
        let rate = file.processingFormat.sampleRate
        var found: [Double] = []
        var last = -1.0
        for (index, sample) in samples.enumerated() where abs(sample) > 0.08 {
            let time = Double(index) / rate
            if time - last > 0.2 || last < 0 { found.append(time) }
            last = time
        }
        return found
    }

    private func expect(_ found: [Double], _ wanted: [Double], within tolerance: Double = 0.02, _ what: Comment) {
        #expect(found.count == wanted.count && zip(found, wanted).allSatisfy { abs($0 - $1) < tolerance }, "\(what): \(found), not \(wanted)")
    }

    // MARK: - A meeting

    /// The owner's case: a headset at 16 kHz whose first audio comes 3 s after
    /// the other side's. Both speak at 5 s and at 7 s of the meeting.
    @Test(arguments: [0.0, 0.15])
    func aLateMicrophoneIsLinedUpInTheMeeting(latency: Double) throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let mac = FakeMac()
        mac.rates[1] = 16_000
        mac.prepare = { $0.latency = latency }
        let lanes = Lanes(mac), recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        mac.now = 110
        lanes.system?.hears(from: 100.1, to: 109, tones: [105...105.5, 107...107.5])
        let mic = mac.opened[0]
        // What the device heard at 105 s carries 105 s + its latency.
        mic.hears(from: 103 + latency, to: 105 + latency, zeros: true)
        mic.hears(from: 105 + latency, to: 105.5 + latency)
        mic.hears(from: 105.5 + latency, to: 107 + latency, zeros: true)
        mic.hears(from: 107 + latency, to: 107.5 + latency)
        try recorder.stop()

        let combined = dir.appendingPathComponent("meeting.m4a")
        try Recorder.combineChannels(
            micURL: dir.appendingPathComponent("mic.m4a"), systemURL: dir.appendingPathComponent("system.m4a"), outputURL: combined
        )
        expect(try onsets(dir.appendingPathComponent("mic.m4a")), [5, 7], "mic.m4a")
        expect(try onsets(dir.appendingPathComponent("system.m4a")), [5, 7], "system.m4a")
        expect(try onsets(combined, channel: 0), [5, 7], "You in meeting.m4a")
        expect(try onsets(combined, channel: 1), [5, 7], "Them in meeting.m4a")
        // The silence is in the count the lane is finished with.
        #expect(try AVAudioFile(forReading: dir.appendingPathComponent("mic.m4a")).length == Int64(7.5 * 16_000))
        #expect(!recorder.micWriteFailed)
    }

    /// The same meeting killed while it records: what is on disk then is lined up too.
    @Test func aRecoveredMeetingIsLinedUp() async throws {
        let dir = try folder()
        let killed = dir.deletingLastPathComponent().appendingPathComponent("meeting-2026-12-27-111500")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let mac = FakeMac()
        mac.rates[1] = 16_000
        let lanes = Lanes(mac), recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        mac.now = 120
        lanes.system?.hears(from: 100.1, to: 112, tones: [105...105.5, 107...107.5])
        let mic = mac.opened[0]
        mic.hears(from: 103, to: 105, zeros: true)
        mic.hears(from: 105, to: 105.5)
        mic.hears(from: 105.5, to: 107, zeros: true)
        mic.hears(from: 107, to: 107.5)
        mic.hears(from: 107.5, to: 112, zeros: true)
        await settle()   // the microphone's queue has written it

        try FileManager.default.createDirectory(at: killed, withIntermediateDirectories: true)
        for name in ["mic.recording.aac", "system.recording.aac"] {
            try Data(contentsOf: dir.appendingPathComponent(name)).write(to: killed.appendingPathComponent(name))
        }
        try UnfinishedMeeting.markerData(host: UnfinishedMeeting.currentHostID).write(to: killed.appendingPathComponent(UnfinishedMeeting.markerFileName))
        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(killed) else {
            Issue.record("not recovered")
            return
        }
        #expect(report.markerRemoved && report.finishedLanes)
        let combined = killed.appendingPathComponent("meeting.m4a")
        expect(try onsets(combined, channel: 0), [5, 7], "You")
        expect(try onsets(combined, channel: 1), [5, 7], "Them")
        try recorder.stop()
    }

    /// The headset goes, for a while there is no microphone at all, then
    /// another one at another rate: what it hears is still at its time.
    @Test func aChangeInTheMiddleKeepsTheLanesLinedUp() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let mac = FakeMac()
        mac.patience = 3
        mac.rates[1] = 16_000
        let lanes = Lanes(mac), recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        let headset = mac.opened[0]
        mac.now = 103
        headset.hears(from: 100.1, to: 102, zeros: true)
        headset.hears(from: 102, to: 102.5)
        headset.stillCaptures = false
        headset.nextChange = .giveUp
        headset.says(.changed)
        await settle()
        mac.now = 110   // looked for all the time, the silence written as it goes
        await until("the dead one is let go") { headset.isStopped }
        headset.nextChange = .reopen(2)
        await until("the other one opens") { mac.hasOpened(2) }
        mac.now = 116
        mac.opened[1].hears(from: 111, to: 113, zeros: true)
        mac.opened[1].hears(from: 113, to: 113.5)
        await settle()
        lanes.system?.hears(from: 100.1, to: 115, tones: [102...102.5, 113...113.5])
        try recorder.stop()
        expect(try onsets(dir.appendingPathComponent("mic.m4a")), [2, 13], "mic.m4a")
        expect(try onsets(dir.appendingPathComponent("system.m4a")), [2, 13], "system.m4a")
        #expect(mac.allStopped)
    }

    /// Nothing is lost while the new one wakes, and nothing is written twice.
    @Test func theOldMicrophoneGoesOnUntilTheNewOneHasSound() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let mac = FakeMac()
        mac.prepare = { if $0.device == 2 { $0.latency = 0.1 } }
        let mic = MicCapture(microphones: mac.microphones())
        let url = dir.appendingPathComponent("mic.recording.aac")
        try mic.start(writingTo: url, anchor: 100)
        mac.now = 110
        let old = mac.opened[0]
        old.hears(from: 100, to: 101)
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new one opens") { mac.hasOpened(2) }
        mac.opened[1].hears(from: 101, to: 102.4, zeros: true)
        await settle()
        #expect(!old.isStopped)
        old.hears(from: 101, to: 102.5)
        mac.opened[1].hears(from: 102.4, to: 104.1)
        await until("the old one is let go") { old.isStopped }
        mic.stop()
        // 104.1 s of the new one's clock is 104 s of sound.
        #expect(abs(mic.framesWritten - 4 * 48_000) < 480)
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        // Sound from end to end: no 50 ms of silence anywhere.
        var quiet = 0, longest = 0
        for frame in 4800..<Int(3.9 * 48_000) {
            quiet = abs(buffer.floatChannelData![0][frame]) < 0.01 ? quiet + 1 : 0
            longest = max(longest, quiet)
        }
        #expect(longest < 2400)
    }

    /// A lane that never had audio stays empty: that is how the app says the
    /// microphone was not recorded.
    @Test func aMicrophoneThatNeverBringsAnythingLeavesNoLane() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let mac = FakeMac()
        let lanes = Lanes(mac), recorder = Recorder(lanes: lanes)
        try recorder.start(outputDir: dir)
        mac.opened[0].stillCaptures = false
        mac.opened[0].nextChange = .giveUp
        mac.opened[0].says(.changed)
        mac.now = 130
        lanes.system?.hears(from: 100, to: 103, tones: [101...102])
        await settle()
        try recorder.stop()
        #expect(recorder.laneOutcomes[Recorder.micFileName] == .empty)
        #expect(UnfinishedMeetingRecovery.microphoneLost(in: dir))
    }

    // MARK: - The lane's file

    private func lane(_ now: @escaping () -> Double = { 200 }) throws -> (lane: LaneRecording, dir: URL, write: (Double, Double) -> Void) {
        let dir = try folder()
        let file = try AudioFormat.openAACFile(at: dir.appendingPathComponent("lane.aac"), sampleRate: 16_000, channels: 1)
        let lane = LaneRecording(file: file, anchor: 100, now: now)
        return (lane, dir, { moment, seconds in
            let frames = AVAudioFrameCount((seconds * 16_000).rounded())
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buffer.frameLength = frames
            lane.append(at: moment, seconds: seconds) { try file.write(from: buffer); return frames }
        })
    }

    @Test func onlyAHoleIsFilled() throws {
        let (lane, dir, write) = try lane()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        write(102, 1)
        #expect(lane.framesWritten == 3 * 16_000 && lane.framesFilled == 2 * 16_000)
        // Unrest of the time stamps, early and late: nothing is added or cut.
        write(103.04, 1)
        write(103.99, 1)
        #expect(lane.framesWritten == 5 * 16_000)
        // A hole takes the lane to where it belongs, small delays before it included.
        write(107, 1)
        #expect(lane.framesWritten == 8 * 16_000)
        // Audio from before the end is written all the same.
        write(106, 1)
        #expect(lane.framesWritten == 9 * 16_000 && !lane.didFail)
    }

    /// A driver without a host clock: the audio is kept, and no hours of silence.
    @Test(arguments: [0, 5, 1e9, Double.nan, .infinity])
    func anImpossibleTimeCountsAsNow(_ moment: Double) throws {
        let (lane, dir, write) = try lane({ 103 })
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        write(moment, 1)
        #expect(lane.framesWritten == 3 * 16_000)
    }

    @Test func aWriteThatFailsLeavesAHoleNotAShift() throws {
        let (lane, dir, write) = try lane()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        write(100, 1)
        lane.append(at: 101, seconds: 1) { throw Refused() }
        write(102, 1)
        #expect(lane.framesWritten == 3 * 16_000 && lane.didFail)
    }

    @Test func silenceIsWrittenOnlyAfterAudio() throws {
        let (lane, dir, write) = try lane()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        lane.pad(through: 105)
        #expect(lane.framesWritten == 0)
        write(100, 1)
        lane.pad(through: 104)
        lane.pad(through: 103)
        lane.pad(through: 1e9)
        #expect(lane.framesWritten == 4 * 16_000)
        write(104, 1)
        #expect(lane.framesWritten == 5 * 16_000)
    }

    // MARK: - Check that

    /// The tail in memory is on the same time line as the files.
    @Test func theTailsLanesLineUp() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let tail = LiveTail(seconds: 20)
        let base = LaneRecording.hostSeconds()   // the tail's clock is the Mac's own
        let mac = FakeMac()
        mac.now = base + 10
        mac.rates[1] = 16_000
        let mic = MicCapture(microphones: mac.microphones())
        mic.tail = tail.mic
        try mic.start(writingTo: dir.appendingPathComponent("mic.aac"), anchor: base)
        let system = try SystemLane(dir.appendingPathComponent("system.aac"), anchor: base, tail: tail.system, now: { base + 10 })
        let feeder = try #require(tail.system.makeFeeder(for: system.lane.file.processingFormat, bufferSize: 4096, catchUp: false))
        _ = feeder
        mac.opened[0].hears(from: base + 3, to: base + 4)
        mic.stop()
        #expect(abs(tail.mic.cursorSeconds - 4) < 0.03)
        let heard = tail.snapshot(from: 0, to: 4).mic
        let first = try #require(heard.firstIndex { abs($0) > 0.05 })
        #expect(abs(Double(first) / 16_000 - 3) < 0.03)
        system.hears(from: base + 1, to: base + 1.01)
        #expect(abs(tail.system.cursorSeconds - 1) < 0.03)
    }

    // MARK: - The microphone itself

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ report: MicrophoneFeed.Report) {
            lock.withLock {
                switch report {
                case .quiet: lines.append("quiet")
                case .lost: lines.append("lost")
                case .back: lines.append("back")
                case .silence(let moment): silentUntil = moment
                }
            }
        }
        private var silentUntil = 0.0
        var silence: Double { lock.withLock { silentUntil } }
        var all: [String] { lock.withLock { lines } }
    }

    private func feed(_ mac: FakeMac, _ reports: Reports = Reports()) -> MicrophoneFeed {
        MicrophoneFeed(microphones: mac.microphones(), makeHandler: { _ in { _, _ in } }, report: { reports.add($0) })
    }

    /// Muted on its own switch: it is the one the user picked, so it is taken in the end.
    @Test func aMicrophoneThatStaysSilentIsTakenAfterAWhile() async throws {
        let mac = FakeMac()
        mac.patience = 0.1
        let feed = feed(mac)
        try feed.start(nil)
        let old = mac.opened[0]
        old.nextChange = .reopen(2)
        old.says(.changed)
        // On a busy machine one can be given up before it is fed: feed them all.
        await until("one takes over") {
            for unit in mac.opened.dropFirst() { unit.hears(from: 101, to: 101.01, zeros: true) }
            return old.isStopped
        }
        #expect(mac.opened.last?.isStopped == false)
        feed.stop()
        #expect(mac.allStopped)
    }

    /// One that opens and brings nothing never costs the one that works.
    @Test func aDeadNewMicrophoneNeverEndsTheOldOne() async throws {
        let mac = FakeMac()
        mac.patience = 0.05
        let reports = Reports(), feed = feed(mac, reports)
        try feed.start(nil)
        let old = mac.opened[0]
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("it is tried again") { mac.opened.count >= 4 }
        #expect(!old.isStopped && reports.all.isEmpty)
        old.nextChange = .keep
        old.says(.changed)
        await until("the search ends") { mac.opened.dropFirst().allSatisfy { $0.isStopped } }
        feed.stop()
    }

    @Test func aLostMicrophoneIsSaidOnceAndComesBack() async throws {
        let mac = FakeMac()
        mac.patience = 3
        let reports = Reports(), feed = feed(mac, reports)
        try feed.start(nil)
        let old = mac.opened[0]
        old.stillCaptures = false
        old.nextChange = .giveUp
        old.says(.changed)
        await until("the meter rests") { reports.all == ["quiet"] }
        mac.now = 104
        await until("it is said") { reports.all == ["quiet", "lost"] }
        try? await Task.sleep(for: .milliseconds(250))   // several more tries
        #expect(reports.all.count == 2 && old.isStopped)
        #expect(reports.silence == 103.5)   // the lane is filled as it goes
        old.nextChange = .reopen(3)
        await until("another opens") { mac.hasOpened(2) }
        mac.opened[1].hears(from: 105, to: 105.1, zeros: true)
        await until("it is back") { reports.all == ["quiet", "lost", "back"] }
        feed.stop()
        #expect(mac.allStopped)
    }

    @Test func aRestartOfCoreAudioLooksThePickUpUntilItOpens() async throws {
        let mac = FakeMac()
        mac.picked = (7, true)
        let feed = feed(mac)
        try feed.start("uid")
        let old = mac.opened[0]
        old.stillCaptures = false
        old.nextChange = .reopen(1)   // what the dead id would lead to
        let tries = OSAllocatedUnfairLock(initialState: 0)
        mac.prepare = { _ in if tries.withLock({ $0 += 1; return $0 }) < 3 { throw Refused() } }
        mac.picked = (9, true)
        old.says(.serviceRestarted)
        await until("it opens") { mac.hasOpened(2) }
        #expect(mac.opened[1].device == 9)
        feed.stop()
    }

    @Test func theStartSaysWhatIsWrong() throws {
        let mac = FakeMac()
        mac.picked = nil
        #expect(throws: DictationCaptureError.self) { try feed(mac).start(nil) }
        mac.picked = (7, true)
        mac.prepare = { $0.refusesToStart = $0.device == 7 }
        let picked = feed(mac)
        try picked.start("uid")   // the system input instead
        #expect(mac.opened.map(\.device) == [7, 1] && mac.opened[0].isStopped)
        picked.stop()
        mac.prepare = { $0.refusesToStart = true }
        #expect(throws: InputUnitError.self) { try feed(mac).start("uid") }
        #expect(mac.allStopped)
    }

    // MARK: - A screen recording

    /// The microphone lands where the picture is, its latency taken off, also
    /// after a change of device.
    @Test func aScreenRecordingsMicrophoneIsInStepWithThePicture() async throws {
        let queue = DispatchQueue(label: "test.audio")
        let rings = AudioRingBox(capacityFrames: 48_000 * 10, channels: 2, tolerance: 96)
        let mac = FakeMac()
        mac.rates[1] = 16_000
        mac.prepare = { $0.latency = $0.device == 1 ? 0.12 : 0.01 }
        let clock = HostClockMath()
        queue.sync { rings.setOrigin(hostTime: AVAudioTime.hostTime(forSeconds: 100), pts: .zero) }
        let source = MicrophoneSource(
            audioQueue: queue, rings: rings, clock: clock, sampleRate: 48_000,
            microphones: mac.microphones(), onStarted: {}, onLost: { _ in }
        )
        try source.start()
        let old = mac.opened[0]
        old.hears(from: 102.12, to: 103.12)          // heard from 102 to 103
        old.stillCaptures = false
        old.nextChange = .reopen(2)
        old.says(.changed)
        await until("the new one opens") { mac.hasOpened(2) }
        mac.opened[1].hears(from: 105.01, to: 106.01)   // from 105 to 106
        await until("the old one is let go") { old.isStopped }
        source.stop()
        let samples: [Float] = queue.sync {
            var out = [Float](repeating: 0, count: 2 * 48_000 * 7)
            _ = out.withUnsafeMutableBufferPointer { rings.readMic(into: $0, count: 48_000 * 7, at: 0) }
            return out
        }
        var found: [Double] = [], last = -1.0
        for frame in 0..<(48_000 * 7) where abs(samples[frame * 2]) > 0.08 {
            let time = Double(frame) / 48_000
            if last < 0 || time - last > 0.2 { found.append(time) }
            last = time
        }
        expect(found, [2, 5], "in the movie")
        #expect(abs(last - 6) < 0.02)
    }
}
