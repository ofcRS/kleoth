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

    private func marker(in folder: Folder) throws {
        try Data().write(to: folder.url(UnfinishedMeeting.markerFileName))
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

        let result = UnfinishedMeetingRecovery.recover(folder.dir, now: Date()) { _ in throw CancellationError() }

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

        let result = UnfinishedMeetingRecovery.recover(folder.dir, now: Date()) { _ in throw Broken() }

        guard case .recovered(let report) = result, case .failed = report.combined else {
            Issue.record("expected a failed combine, got \(result)")
            return
        }
        // The transcription rebuilds it when it is needed (`rebuildCombinedAudioIfMissing`).
        #expect(report.markerRemoved)
        #expect(UnfinishedMeetingRecovery.candidates(in: folder.base).isEmpty)
    }

    // MARK: - Lanes the pass cannot read

    @Test func anUnreadableLaneIsKeptAndTheOtherSaved() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        try Data(repeating: 0, count: 2_048).write(to: folder.url("mic.recording.aac"))
        try marker(in: folder)

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        guard case .unreadable = report.lanes["mic.m4a"] else {
            Issue.record("the zeroed lane must be reported unreadable, got \(String(describing: report.lanes["mic.m4a"]))")
            return
        }
        // Its bytes stay; the meeting is the other side alone, playable.
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.recording.aac", "system.m4a"])
        #expect(Recorder.holdsAudio(folder.url("meeting.m4a")))
    }

    @Test func aLaneAFinishedStopCouldNotReadIsTriedAgainWithoutAnotherHandOff() throws {
        // The stop finished (marker gone, meta.json written, the meeting
        // handed on) but could not read the microphone's lane: each launch
        // tries it again, and never hands the meeting on a second time.
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.base) }
        try killedLanes(in: folder)
        _ = CaptureLaneFile.finish(inFlight: folder.url("system.recording.aac"), final: folder.url("system.m4a"), validFrames: nil)
        try Data(repeating: 0, count: 2_048).write(to: folder.url("mic.recording.aac"))
        try age(folder.url("mic.recording.aac"), by: 3_600)
        try Data(#"{"title": "Weekly sync", "date": "2026-12-07", "participants": [], "consent_acknowledged": true}"#.utf8)
            .write(to: folder.url("meta.json"))

        guard case .recovered(let report) = UnfinishedMeetingRecovery.recover(folder.dir) else {
            Issue.record("expected a recovery")
            return
        }
        #expect(!report.finishedAStop)
        #expect(!report.markerExisted)
        #expect(try folder.names() == ["meeting.m4a", "meta.json", "mic.recording.aac", "system.m4a"])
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
        #expect(report.finishedAStop)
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
}
