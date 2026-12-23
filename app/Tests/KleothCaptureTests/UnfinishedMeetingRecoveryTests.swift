import AVFoundation
import Foundation
import KleothCore
import Testing
@testable import KleothCapture

/// The launch pass over meetings whose stop never finished
/// (`UnfinishedMeetingRecovery`, docs/plans/2026-12-07-unfinished-meetings.md),
/// on invented folders: lanes cut while their writer was open (what a kill
/// leaves), a quit's leftovers, and a recording still in progress.
@Suite struct UnfinishedMeetingRecoveryTests {
    private struct Folder {
        let base: URL
        let dir: URL
        func url(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
    }

    private func makeFolder(name: String = "meeting-2026-12-07-101500") throws -> Folder {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-recovery-tests-\(UUID().uuidString)", isDirectory: true)
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Folder(base: base, dir: dir)
    }

    private func tone(_ file: AVAudioFile, frames total: Int) throws {
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        var written = 0
        while written < total {
            let count = min(4096, total - written)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let planes = try #require(buffer.floatChannelData)
            for frame in 0..<count {
                let sample = Float(0.3 * sin(2 * .pi * 250 * Double(written + frame) / format.sampleRate))
                if format.isInterleaved {
                    for channel in 0..<channels { planes[0][frame * channels + channel] = sample }
                } else {
                    for channel in 0..<channels { planes[channel][frame] = sample }
                }
            }
            try file.write(from: buffer)
            written += count
        }
    }

    private func openMic(_ url: URL) throws -> AVAudioFile {
        try AudioFormat.openAACFile(at: url, sampleRate: 16_000, channels: 1)
    }

    private func openSystem(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting: url, settings: AudioFormat.aacSettings(sampleRate: 48_000, channels: 2),
                        commonFormat: .pcmFormatFloat32, interleaved: true)
    }

    /// Both lanes as a kill leaves them: the bytes on disk while each writer
    /// was still open, under their in-flight names.
    private func killedLanes(in folder: Folder, micSeconds: Double = 3, systemSeconds: Double = 4) throws {
        let scratch = folder.base.appendingPathComponent("writers", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let micOpen = scratch.appendingPathComponent("mic.aac")
        let systemOpen = scratch.appendingPathComponent("system.aac")
        let mic = try openMic(micOpen)
        let system = try openSystem(systemOpen)
        try withExtendedLifetime((mic, system)) {
            try tone(mic, frames: Int(16_000 * micSeconds))
            try tone(system, frames: Int(48_000 * systemSeconds))
            try Data(contentsOf: micOpen).write(to: folder.url("mic.recording.aac"))
            try Data(contentsOf: systemOpen).write(to: folder.url("system.recording.aac"))
        }
    }

    /// A marker as a recording on this Mac (or `host`) leaves it at a crash:
    /// named, unlocked.
    private func marker(in folder: Folder, host: String? = UnfinishedMeeting.currentHostID) throws {
        try UnfinishedMeeting.markerData(host: host).write(to: folder.url(UnfinishedMeeting.markerFileName))
    }

    private func recover(
        _ folder: Folder, combine: @escaping (URL) throws -> Double = MeetingAudioRepair.writeCombinedFile(in:),
        beforeLock: () -> Void = {}, failing lane: String? = nil
    ) -> UnfinishedMeetingRecovery.Result {
        UnfinishedMeetingRecovery.recover(
            folder.dir, now: Date(), thisHost: UnfinishedMeeting.currentHostID, combine: combine, beforeLock: beforeLock,
            finish: { inFlight, final, frames in
                // A failure a later try may not have (an I/O error, a full disk).
                if final.lastPathComponent == lane { return .unreadable("write packets failed (-36)") }
                return CaptureLaneFile.finish(inFlight: inFlight, final: final, validFrames: frames)
            }
        )
    }

    private func age(_ url: URL, by seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    private func seconds(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    // MARK: - A kill

    @Test func aKilledRecordingIsFinishedLikeAStop() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)
        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).map(\.lastPathComponent) == [folder.dir.lastPathComponent])

        let result = UnfinishedMeetingRecovery.recover(folder.dir)

        guard case .recovered(let report) = result else {
            Issue.record("expected a recovery, got \(result)")
            return
        }
        #expect(report.wroteMetadata)
        #expect(report.markerRemoved)
        guard case .rebuilt = report.combined else {
            Issue.record("expected meeting.m4a rebuilt, got \(report.combined)")
            return
        }
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
        #expect(abs(try seconds(folder.url("mic.m4a")) - 3) < 0.35)
        #expect(abs(try seconds(folder.url("system.m4a")) - 4) < 0.15)
        #expect(abs(try seconds(folder.url("meeting.m4a")) - (try seconds(folder.url("system.m4a")))) < 0.01)
        let metadata = try MeetingStore(baseDir: folder.base).loadMetadata(in: folder.dir)
        #expect(metadata.date == "2026-12-07")
        #expect(metadata.consentAcknowledged)
        #expect(metadata.title.hasPrefix("Recording · "))
        // Done: the next launch has nothing to look at.
        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).isEmpty)
        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .notUnfinished)
    }

    @Test func aKillWithNoMarkerIsRecoveredOnceItsLanesAreOld() throws {
        // A marker that could not be made: only the lanes' age tells.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)

        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .beingRecorded)
        #expect(try folder.names() == ["mic.recording.aac", "system.recording.aac"])

        for name in ["mic.recording.aac", "system.recording.aac"] {
            try age(folder.url(name), by: UnfinishedMeeting.liveWriteWindow + 5)
        }
        guard case .recovered = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("old lanes with no marker must be recovered")
            return
        }
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
    }

    // MARK: - A recording in progress

    @Test func aRecordingInProgressIsNeverTouched() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        // Old files, but the recording's marker is held: it is live.
        for name in ["mic.recording.aac", "system.recording.aac"] {
            try age(folder.url(name), by: 3_600)
        }
        let recording = try #require(UnfinishedMeetingMarker.begin(in: folder.dir))
        let before = try folder.names()
        let micBytes = try Data(contentsOf: folder.url("mic.recording.aac"))

        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .beingRecorded)

        #expect(try folder.names() == before)
        #expect(try Data(contentsOf: folder.url("mic.recording.aac")) == micBytes)
        recording.release()
    }

    // MARK: - A quit

    @Test func aQuitsLeftoversGetOnlyTheCombinedFile() throws {
        // The quit closed and finished the lanes and wrote meta.json; the
        // combine did not finish in its budget. meta.json is the stop's, with
        // the context only that process knew: never written over.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = CaptureLaneFile.finish(inFlight: folder.url("mic.recording.aac"), final: folder.url("mic.m4a"), validFrames: nil)
        _ = CaptureLaneFile.finish(inFlight: folder.url("system.recording.aac"), final: folder.url("system.m4a"), validFrames: nil)
        let meta = Data(#"{"title": "Recording · Zoom · Dec 7, 10:15", "date": "2026-12-07", "participants": [], "consent_acknowledged": true, "context": {"service": "Zoom"}}"#.utf8)
        try meta.write(to: folder.url("meta.json"))
        try marker(in: folder)
        let micBytes = try Data(contentsOf: folder.url("mic.m4a"))

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(!report.wroteMetadata)
        #expect(report.lanes.isEmpty)
        #expect(try Data(contentsOf: folder.url("meta.json")) == meta)
        #expect(try Data(contentsOf: folder.url("mic.m4a")) == micBytes)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
        #expect(Recorder.holdsAudio(folder.url("meeting.m4a")))
    }

    @Test func aCombineStoppedForACaptureKeepsTheMarker() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)

        let result = recover(folder, combine: { _ in throw CancellationError() })

        guard case .recovered(let report) = result else {
            Issue.record("expected a recovery, got \(result)")
            return
        }
        #expect(report.combined == .cancelled)
        #expect(!report.markerRemoved)
        // Lanes and meta.json are done; the marker brings the folder back for the combine.
        #expect(try folder.names() == [".recording", "meta.json", "mic.m4a", "system.m4a"])
        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).count == 1)
    }

    @Test func aCombineThatFailsIsNotRetriedAtEveryLaunch() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)
        struct Broken: Error {}

        let result = recover(folder, combine: { _ in throw Broken() })

        guard case .recovered(let report) = result, case .failed = report.combined else {
            Issue.record("expected a failed combine, got \(result)")
            return
        }
        // The transcription rebuilds it when it is needed (`rebuildCombinedAudioIfMissing`).
        #expect(report.markerRemoved)
        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).isEmpty)
    }

    // MARK: - Lanes the pass cannot read

    @Test func aLaneThatCanNeverBeReadIsKeptAsideAndTheMeetingGoesOn() throws {
        // A lane with no frame in it (or not AAC-LC): no later launch reads it.
        // It is kept under the damaged name, nothing waits for it, and the
        // meeting goes on with the other side — which says what is missing.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        let zeros = Data(repeating: 0, count: 2_048)
        try zeros.write(to: folder.url("system.recording.aac"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.lanes["mic.m4a"]?.isFinished == true)
        #expect(report.lanesLeftUnfinished.isEmpty)
        #expect(report.lanesUnusable == ["system.m4a": "system.recording.damaged.aac"])
        #expect(handOff(report, hasTranscript: false) == .transcribe)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.recording.damaged.aac"])
        #expect(try Data(contentsOf: folder.url("system.recording.damaged.aac")) == zeros)
        #expect(Recorder.holdsAudio(folder.url("meeting.m4a")))
        #expect(!UnfinishedMeetingRecovery.isCandidate(folder.dir))
        #expect(UnfinishedMeetingRecovery.unusableLanes(in: folder.dir) == ["system.m4a": "system.recording.damaged.aac"])
    }

    @Test func aLaneAFinishedStopCouldNotReadIsTriedAgainWithoutAnotherHandOff() throws {
        // The stop finished (marker gone, meta.json written, the meeting
        // handed on) but could not finish the microphone's lane (a failure a
        // later try may not have): each launch tries it again, and never
        // hands the meeting on a second time.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = CaptureLaneFile.finish(inFlight: folder.url("system.recording.aac"), final: folder.url("system.m4a"), validFrames: nil)
        try age(folder.url("mic.recording.aac"), by: 3_600)
        try Data(#"{"title": "Weekly sync", "date": "2026-12-07", "participants": [], "consent_acknowledged": true}"#.utf8)
            .write(to: folder.url("meta.json"))

        guard case .recovered(let report) = recover(folder, failing: "mic.m4a") else {
            Issue.record("expected a recovery")
            return
        }
        #expect(!report.markerFound)
        #expect(!report.finishedLanes)
        #expect(handOff(report, hasTranscript: false) == .none)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.recording.aac", "system.m4a"])
        // The next launch tries the lane again, and does not combine again.
        let combined = try Data(contentsOf: folder.url("meeting.m4a"))
        guard case .recovered(let again) = recover(folder, combine: { _ in
            Issue.record("meeting.m4a must not be rebuilt when no lane was finished")
            return 0
        }, failing: "mic.m4a") else {
            Issue.record("expected a second look")
            return
        }
        #expect(again.combined == .notNeeded)
        #expect(try Data(contentsOf: folder.url("meeting.m4a")) == combined)
    }

    private func handOff(
        _ report: UnfinishedMeetingRecovery.Report, hasTranscript: Bool, before: Set<UnfinishedMeeting.HandOff> = []
    ) -> UnfinishedMeeting.HandOff {
        UnfinishedMeeting.handOff(
            markerFound: report.markerFound, wroteMetadata: report.wroteMetadata, finishedLanes: report.finishedLanes,
            lanesLeftUnfinished: !report.lanesLeftUnfinished.isEmpty, autoTranscribe: true,
            alreadyHandedOff: { before.contains($0) }, hasTranscript: hasTranscript
        )
    }

    // MARK: - 0.7.1 (design §10)

    /// A lane as a real meeting's starts: `silent` seconds of digital
    /// silence (11–13 byte frames), then sound; closed (a normal stop).
    private func laneOpeningWithSilence(at url: URL, rate: Double, channels: Int, silent: Double, sound: Double) throws {
        let file = channels == 1
            ? try openMic(url)
            : try openSystem(url)
        let format = file.processingFormat
        let silentFrames = Int(rate * silent)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var written = 0
        let total = silentFrames + Int(rate * sound)
        while written < total {
            let count = min(4096, total - written)
            buffer.frameLength = AVAudioFrameCount(count)
            let planes = try #require(buffer.floatChannelData)
            for frame in 0..<count {
                let index = written + frame
                let sample = index < silentFrames ? 0 : Float(0.3 * sin(2 * .pi * 250 * Double(index) / rate))
                if format.isInterleaved {
                    for channel in 0..<channels { planes[0][frame * channels + channel] = sample }
                } else {
                    for channel in 0..<channels { planes[channel][frame] = sample }
                }
            }
            try file.write(from: buffer)
            written += count
        }
    }

    @Test func aFolderThe071PassLeftIsFinishedAndTranscribedAgain() throws {
        // What 0.7.1 left on a real meeting: the microphone's lane finished,
        // the system lane (silent at first) not, `meeting.m4a` combined from
        // the microphone alone, the marker gone, and a transcript of the
        // microphone alone. The next launch finishes the lane, combines both,
        // and hands the meeting on again — once.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try laneOpeningWithSilence(at: folder.url("mic.recording.aac"), rate: 16_000, channels: 1, silent: 0, sound: 4)
        _ = CaptureLaneFile.finish(inFlight: folder.url("mic.recording.aac"), final: folder.url("mic.m4a"), validFrames: nil)
        try laneOpeningWithSilence(at: folder.url("system.recording.aac"), rate: 48_000, channels: 2, silent: 2, sound: 2)
        try age(folder.url("system.recording.aac"), by: 3_600)
        try MeetingAudioRepair.writeCombinedFile(in: folder.dir)
        let micOnly = try Data(contentsOf: folder.url("meeting.m4a"))
        try Data(#"{"title": "Weekly sync", "date": "2026-12-07", "participants": [], "consent_acknowledged": true}"#.utf8)
            .write(to: folder.url("meta.json"))
        try Data("{}".utf8).write(to: folder.url("transcript.json"))
        #expect(UnfinishedMeetingRecovery.isCandidate(folder.dir))

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.lanes["system.m4a"]?.isFinished == true)
        #expect(report.lanesLeftUnfinished.isEmpty)
        guard case .rebuilt = report.combined else {
            Issue.record("expected meeting.m4a rebuilt, got \(report.combined)")
            return
        }
        #expect(try Data(contentsOf: folder.url("meeting.m4a")) != micOnly)
        #expect(abs(try seconds(folder.url("system.m4a")) - 4) < 0.1)
        // 0.7.1 recorded its (one-lane) hand-off under `.transcribe`.
        #expect(handOff(report, hasTranscript: true, before: [.transcribe]) == .transcribeAgain)
        #expect(!UnfinishedMeetingRecovery.isCandidate(folder.dir))
    }

    @Test func aLaneLeftUnfinishedHoldsTheMeetingBack() throws {
        // A finish that failed in a way a later try may not (an I/O error, a
        // full disk): the meeting is not handed on from the other lane alone;
        // the lane stays under its name for the next launch. (A lane that can
        // never be read lets it go: `aLaneThatCanNeverBeReadIsKeptAsideAndTheMeetingGoesOn`.)
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)

        guard case .recovered(let report) = recover(folder, failing: "system.m4a") else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.lanes["mic.m4a"]?.isFinished == true)
        #expect(report.lanesLeftUnfinished == ["system.m4a"])
        #expect(report.lanesUnusable.isEmpty)
        #expect(handOff(report, hasTranscript: false) == .none)
        #expect(UnfinishedMeetingRecovery.isCandidate(folder.dir))
        #expect(FileManager.default.fileExists(atPath: folder.url("system.recording.aac").path))
        #expect(UnfinishedMeetingRecovery.unusableLanes(in: folder.dir).isEmpty)

        // The next launch's try works: finished, combined, handed on. (The
        // marker went; the lane counts as quiet once old.)
        try age(folder.url("system.recording.aac"), by: 3_600)
        guard case .recovered(let next) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a second look")
            return
        }
        #expect(next.lanes["system.m4a"]?.isFinished == true)
        #expect(handOff(next, hasTranscript: false) == .transcribe)
        #expect(!UnfinishedMeetingRecovery.isCandidate(folder.dir))
    }

    @Test func aShorterFinishedFileAtAnotherRateIsKeptAside() throws {
        // Seconds decide, not frames: a 3 s `mic.m4a` at 48 kHz holds more
        // frames than the 6 s lane at 16 kHz, and less of the meeting.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder, micSeconds: 6, systemSeconds: 6)
        do {
            let other = try AVAudioFile(
                forWriting: folder.url("mic.m4a"), settings: AudioFormat.aacSettings(sampleRate: 48_000, channels: 1),
                commonFormat: .pcmFormatFloat32, interleaved: false
            )
            try tone(other, frames: 48_000 * 3)
        }
        let early = try Data(contentsOf: folder.url("mic.m4a"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.setAside == ["mic.m4a": "mic.before-recovery.m4a"])
        #expect(try Data(contentsOf: folder.url("mic.before-recovery.m4a")) == early)
        let finished = try seconds(folder.url("mic.m4a"))
        #expect(finished > 5.5 && finished <= 6, "finished lane: \(finished) s")
    }

    @Test func anInFlightFileThatCannotBeMeasuredIsKeptAsideBesideTheFinishedOne() throws {
        // A readable `mic.m4a` beside an in-flight file the pass cannot
        // measure (no frame in it): neither is deleted. The `.m4a` stays the
        // lane; the in-flight file goes under a name the pass never revisits.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = CaptureLaneFile.finish(inFlight: folder.url("mic.recording.aac"), final: folder.url("mic.m4a"), validFrames: nil)
        let finished = try Data(contentsOf: folder.url("mic.m4a"))
        let junk = Data(repeating: 0x5A, count: 2_048)
        try junk.write(to: folder.url("mic.recording.aac"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.keptAside == ["mic.m4a": "mic.recording.kept.aac"])
        #expect(!report.discarded.contains("mic.m4a"))
        #expect(try Data(contentsOf: folder.url("mic.m4a")) == finished)
        #expect(try Data(contentsOf: folder.url("mic.recording.kept.aac")) == junk)
        #expect(!UnfinishedMeetingRecovery.isCandidate(folder.dir))
        #expect(UnfinishedMeetingRecovery.unusableLanes(in: folder.dir).isEmpty)
    }

    @Test func aShorterFinishedFileIsKeptAsideNotWrittenOver() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder, micSeconds: 6, systemSeconds: 6)
        // A `mic.m4a` made from the first part of the lane (a copy taken early).
        let whole = try Data(contentsOf: folder.url("mic.recording.aac"))
        let scratch = folder.base.appendingPathComponent("early", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try whole.prefix(whole.count / 3).write(to: scratch.appendingPathComponent("mic.recording.aac"))
        _ = CaptureLaneFile.finish(
            inFlight: scratch.appendingPathComponent("mic.recording.aac"), final: folder.url("mic.m4a"), validFrames: nil
        )
        let early = try Data(contentsOf: folder.url("mic.m4a"))
        let earlySeconds = try seconds(folder.url("mic.m4a"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.setAside == ["mic.m4a": "mic.before-recovery.m4a"])
        #expect(try Data(contentsOf: folder.url("mic.before-recovery.m4a")) == early)
        #expect(try seconds(folder.url("mic.m4a")) > earlySeconds + 2)
        #expect(!FileManager.default.fileExists(atPath: folder.url("mic.recording.aac").path))
    }

    @Test func aFinishedFileThatHoldsTheWholeLaneIsKept() throws {
        // A finish cut between its rename and its removal of the in-flight
        // file: both hold the same frames. The `.m4a` stays as it is.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        let copy = try Data(contentsOf: folder.url("mic.recording.aac"))
        _ = CaptureLaneFile.finish(inFlight: folder.url("mic.recording.aac"), final: folder.url("mic.m4a"), validFrames: nil)
        try copy.write(to: folder.url("mic.recording.aac"))
        let finished = try Data(contentsOf: folder.url("mic.m4a"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.discarded == ["mic.m4a"])
        #expect(report.setAside.isEmpty)
        #expect(try Data(contentsOf: folder.url("mic.m4a")) == finished)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
    }

    @Test func aKillReportsTheStopItFinished() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)
        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.markerFound)
        #expect(report.finishedLanes)
        #expect(handOff(report, hasTranscript: false) == .transcribe)
    }

    // MARK: - Review round (design §9)

    @Test func anotherMacsMarkerLeavesTheFolderUntouchedHoweverOld() throws {
        // A meetings folder synced between Macs: the other Mac may be
        // recording it right now, and its lock cannot be seen from here.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder, host: "0123456789abcdef")
        for name in ["mic.recording.aac", "system.recording.aac", UnfinishedMeeting.markerFileName] {
            try age(folder.url(name), by: 30 * 86_400)
        }
        let before = try folder.names()
        let bytes = try before.map { try Data(contentsOf: folder.url($0)) }

        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .otherMac)

        #expect(try folder.names() == before)
        #expect(try before.map { try Data(contentsOf: folder.url($0)) } == bytes)
    }

    @Test func aMarkerThatNamesNoMacWaitsForItsLanesToGoQuietThenGoes() throws {
        // Unreadable (or from a volume without locks): the lanes' age decides,
        // and once they are quiet the marker is removed, never left to bring
        // the folder back (or hand it on) at every launch.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try Data().write(to: folder.url(UnfinishedMeeting.markerFileName))

        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .beingRecorded)
        #expect(try folder.names() == [".recording", "mic.recording.aac", "system.recording.aac"])

        for name in ["mic.recording.aac", "system.recording.aac", UnfinishedMeeting.markerFileName] {
            try age(folder.url(name), by: UnfinishedMeeting.liveWriteWindow + 5)
        }
        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("quiet lanes under an unknown marker must be recovered")
            return
        }
        #expect(report.markerRemoved)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
        #expect(UnfinishedMeetingRecovery.recover(folder.dir) == .notUnfinished)
    }

    @Test func aStopThatFinishesWhileThePassLooksIsNotHandedOnAgain() throws {
        // The pass listed the folder with its marker; the stop finished (its
        // lanes, meta.json, the hand-off, then the marker) before the pass's
        // lock. Under the lock the folder is a finished meeting.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = Recorder.finishLaneFiles(in: folder.dir, frames: nil)
        try MeetingAudioRepair.writeCombinedFile(in: folder.dir)
        try Data(#"{"title": "Weekly sync", "date": "2026-12-07", "participants": [], "consent_acknowledged": true}"#.utf8)
            .write(to: folder.url("meta.json"))
        let stop = try #require(UnfinishedMeetingMarker.begin(in: folder.dir))
        #expect(UnfinishedMeetingRecovery.isCandidate(folder.dir))

        let result = recover(folder, beforeLock: { stop.finish() })

        #expect(result == .notUnfinished)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
    }

    @Test func aLaneFinishedByThePassRebuildsTheCombinedFileTheStopMade() throws {
        // The stop could not finish the microphone's lane: it combined the
        // other side alone. The pass finishes the lane, so `meeting.m4a` is
        // made again with both, and the meeting needs its transcription again.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = CaptureLaneFile.finish(inFlight: folder.url("system.recording.aac"), final: folder.url("system.m4a"), validFrames: nil)
        try MeetingAudioRepair.writeCombinedFile(in: folder.dir)
        let systemOnly = try Data(contentsOf: folder.url("meeting.m4a"))
        try Data(#"{"title": "Weekly sync", "date": "2026-12-07", "participants": [], "consent_acknowledged": true}"#.utf8)
            .write(to: folder.url("meta.json"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.finishedLanes)
        guard case .rebuilt = report.combined else {
            Issue.record("expected meeting.m4a rebuilt, got \(report.combined)")
            return
        }
        #expect(try Data(contentsOf: folder.url("meeting.m4a")) != systemOnly)
        #expect(handOff(report, hasTranscript: true) == .transcribeAgain)
        // The microphone's channel is in it now.
        let combined = try AVAudioFile(forReading: folder.url("meeting.m4a"))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: combined.processingFormat, frameCapacity: AVAudioFrameCount(combined.length)))
        try combined.read(into: buffer)
        let mic = try #require(buffer.floatChannelData)[0]
        let peak = (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, abs(mic[$1])) }
        #expect(peak > 0.05)
    }

    @Test func aMarkerOnAVolumeWithoutLocksGoesOnceTheLanesAreQuiet() throws {
        // `flock` fails with ENOTSUP (some network and FAT volumes): the
        // marker proves nothing either way. Fresh lanes wait; quiet ones are
        // finished and the marker is removed without its lock, so it never
        // brings the folder back (or hands it on) at every launch.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try marker(in: folder)
        let noLocks: (Int32) -> Int32 = { _ in errno = ENOTSUP; return -1 }
        let look = { recoverWithoutLocks(folder, lock: noLocks) }

        #expect(look() == .beingRecorded)
        #expect(try folder.names() == [".recording", "mic.recording.aac", "system.recording.aac"])

        for name in ["mic.recording.aac", "system.recording.aac", UnfinishedMeeting.markerFileName] {
            try age(folder.url(name), by: UnfinishedMeeting.liveWriteWindow + 5)
        }
        guard case .recovered(let report) = look() else {
            Issue.record("quiet lanes on a volume without locks must be recovered")
            return
        }
        #expect(report.markerFound)
        #expect(report.markerRemoved)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.m4a", "system.m4a"])
        #expect(look() == .notUnfinished)
    }

    private func recoverWithoutLocks(_ folder: Folder, lock: @escaping (Int32) -> Int32) -> UnfinishedMeetingRecovery.Result {
        UnfinishedMeetingRecovery.recover(
            folder.dir, now: Date(), thisHost: UnfinishedMeeting.currentHostID,
            combine: MeetingAudioRepair.writeCombinedFile(in:), beforeLock: {}, lock: lock
        )
    }

    @Test func aFolderWithNothingButTheMarkerAndEmptyLanesIsRemoved() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try Data().write(to: folder.url("mic.recording.aac"))
        try Data().write(to: folder.url("system.recording.aac"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.removedFolder)
        #expect(!report.wroteMetadata)
        #expect(!FileManager.default.fileExists(atPath: folder.dir.path))
    }

    /// A failure Kleoth noted about a meeting that has no sound keeps no empty folder.
    @Test func aLeftoverWithOnlyKleothsOwnStatusFilesIsRemoved() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try Data().write(to: folder.url("mic.recording.aac"))
        try Data().write(to: folder.url("system.recording.aac"))
        try marker(in: folder)
        try MeetingStatusStore().recordFailure(.audio, message: "The microphone stopped.", at: Date(), in: folder.dir)
        #expect(try folder.names().contains(MeetingStatusStore.lockName))

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(report.removedFolder)
        #expect(!FileManager.default.fileExists(atPath: folder.dir.path))
    }

    @Test func aFolderWithAnythingElseInItIsKeptAndGetsNoMetadata() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try Data().write(to: folder.url("mic.recording.aac"))
        try Data().write(to: folder.url("system.recording.aac"))
        try Data("mine".utf8).write(to: folder.url("notes.txt"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(!report.removedFolder)
        #expect(!report.wroteMetadata)
        #expect(report.markerRemoved)
        #expect(try folder.names() == ["notes.txt"])
    }

    @Test func onlyMeetingFoldersWithTheMarkerOrAnInFlightLaneAreCandidates() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        let finished = folder.base.appendingPathComponent("meeting-2026-12-06-090000", isDirectory: true)
        try FileManager.default.createDirectory(at: finished, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: finished.appendingPathComponent("meta.json"))
        let other = folder.base.appendingPathComponent("screen-recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data().write(to: other.appendingPathComponent(UnfinishedMeeting.markerFileName))
        try marker(in: folder)

        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).map(\.lastPathComponent) == [folder.dir.lastPathComponent])
    }

    // MARK: - A lost microphone

    @Test func aMicrophoneIsLostOnlyWhenNothingOfItIsLeft() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        let mic = folder.url("mic.m4a")
        let lost = { UnfinishedMeetingRecovery.microphoneLost(in: folder.dir) }
        func write(_ url: URL, _ frames: AVAudioFrameCount) throws {
            let file = try AVAudioFile(forWriting: url, settings: AudioFormat.aacSettings(sampleRate: 48_000, channels: 1))
            let silence = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            silence.frameLength = frames
            try file.write(from: silence)
        }
        do { try tone(openSystem(folder.url("system.m4a")), frames: 48_000) }

        #expect(lost())
        try Data().write(to: mic)
        #expect(lost())
        let typeBox = Data([0, 0, 0, 28]) + Data("ftypM4A ".utf8) + Data(count: 16)
        try typeBox.write(to: mic)
        #expect(lost())

        // Something of it is there, readable or not.
        for unopenable in [typeBox + Data([0, 0, 0x1F, 0xE4]) + Data("mdat".utf8) + Data(repeating: 7, count: 8156),
                           Data(repeating: 7, count: 8192)] {
            try unopenable.write(to: mic)
            #expect(!Recorder.holdsAudio(mic))
            #expect(!lost())
        }
        try FileManager.default.removeItem(at: mic)
        for name in ["mic.recording.aac", "mic.recording.damaged.aac", "mic.before-recovery.m4a"] {
            try Data([1]).write(to: folder.url(name))
            #expect(!lost(), "\(name)")
            try Data().write(to: folder.url(name))
            #expect(lost(), "\(name), empty")
            try FileManager.default.removeItem(at: folder.url(name))
        }
        try write(mic, 48_000)
        #expect(Recorder.holdsAudio(mic))
        #expect(!lost())

        // No sound from either side says nothing about the microphone.
        try FileManager.default.removeItem(at: mic)
        try Data().write(to: folder.url("system.m4a"))
        #expect(!lost())
    }
}
