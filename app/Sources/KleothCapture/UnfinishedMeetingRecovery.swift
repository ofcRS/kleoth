import Foundation
import KleothCore

/// The launch pass over meetings whose stop never finished
/// (`UnfinishedMeeting`, docs/plans/2026-12-07-unfinished-meetings.md): a
/// quit while one recorded, a crash, a kill, a power cut. For each folder
/// holding the marker or an in-flight lane, it finishes the lanes into
/// `mic.m4a` / `system.m4a`, writes a minimal `meta.json` when the stop wrote
/// none, combines `meeting.m4a`, and removes the marker — the state a normal
/// stop leaves. A folder whose marker another holder has locked is being
/// recorded and is never touched.
///
/// File work only, one folder per call, safe off the main actor. The app
/// runs it at launch (`RecordingController`), one folder at a time on a
/// utility task, waiting while a capture runs.
public enum UnfinishedMeetingRecovery {
    public enum CombineOutcome: Sendable, Equatable {
        /// `meeting.m4a` was already there and readable.
        case notNeeded
        case rebuilt(seconds: Double)
        /// Neither lane holds audio: nothing to combine.
        case noAudio
        /// The combine failed; a transcription rebuilds it when it needs it
        /// (`rebuildCombinedAudioIfMissing`). Not retried at every launch.
        case failed(String)
        /// Stopped (the task was cancelled: a capture started, or the app
        /// quit): the marker stays and the next pass combines it.
        case cancelled
    }

    public struct Report: Sendable, Equatable {
        public var folder: String
        /// The marker was there: the folder's stop never finished (a quit, a
        /// crash), as opposed to a lane a finished stop could not read.
        public var markerExisted: Bool
        /// How each lane it rebuilt went, by file name (`mic.m4a`).
        public var lanes: [String: CaptureLaneFile.Outcome]
        /// Lanes whose in-flight file was dropped (already finished, or empty).
        public var discarded: [String]
        public var wroteMetadata: Bool
        public var combined: CombineOutcome
        public var markerRemoved: Bool

        /// The pass did what the meeting's stop never got to: it had the
        /// marker, or no `meta.json` (a crash with no marker made). The app
        /// then hands it on as that stop would have (auto-transcribe).
        public var finishedAStop: Bool { markerExisted || wroteMetadata }
    }

    public enum Result: Sendable, Equatable {
        case notUnfinished
        case beingRecorded
        case recovered(Report)
    }

    /// The `meeting-*` folders directly under `baseDir` that hold the marker
    /// or an in-flight lane, oldest first. Lists each folder (hidden files
    /// included); opens nothing.
    public static func candidates(in baseDir: URL) -> [URL] {
        MeetingAudioRepair.meetingFolders(in: baseDir).filter { dir in
            UnfinishedMeeting.isCandidate(fileNames: (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        }
    }

    /// Finishes one folder, holding its marker's lock while it works.
    public static func recover(_ dir: URL, now: Date = Date()) -> Result {
        recover(dir, now: now, combine: MeetingAudioRepair.writeCombinedFile(in:))
    }

    /// The same, with the combine injectable (tests make it fail or stop).
    static func recover(_ dir: URL, now: Date, combine: (URL) throws -> Double) -> Result {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        guard UnfinishedMeeting.isCandidate(fileNames: names) else { return .notUnfinished }

        // The lock first, so a recording that starts writing meanwhile, or a
        // second pass, finds it held. Locking makes the file when it is not
        // there: one made here is removed again if the folder is left alone.
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)
        let markerExisted = names.contains(UnfinishedMeeting.markerFileName)
        var lock: AfterMeetingLock?
        let lockState: UnfinishedMeeting.LockState
        switch AfterMeetingLock.tryLock(markerURL) {
        case .acquired(let held):
            lock = held
            lockState = .acquired
        case .busy:
            lockState = .busy
        case .unavailable:
            lockState = .unavailable
        }
        defer { lock?.release() }

        let snapshot = UnfinishedMeeting.Snapshot(
            folderName: dir.lastPathComponent,
            markerExisted: markerExisted,
            lock: lockState,
            lanes: UnfinishedMeeting.laneFileNames.map { lane(named: $0, in: dir) },
            hasMetadata: fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path),
            combinedReadable: Recorder.holdsAudio(dir.appendingPathComponent(MeetingAudioRepair.combinedFileName))
        )
        let plan: UnfinishedMeeting.Plan
        switch UnfinishedMeeting.assess(snapshot, now: now) {
        case .notUnfinished:
            if lock != nil, !markerExisted { unlink(markerURL.path) }
            return .notUnfinished
        case .beingRecorded:
            if lock != nil, !markerExisted { unlink(markerURL.path) }
            return .beingRecorded
        case .recover(let decided):
            plan = decided
        }

        CaptureLaneFile.removeTemporaryFiles(in: dir)
        var report = Report(
            folder: dir.lastPathComponent, markerExisted: markerExisted, lanes: [:], discarded: [],
            wroteMetadata: false, combined: .notNeeded, markerRemoved: false
        )
        for name in plan.discardInFlight {
            let final = dir.appendingPathComponent(name)
            try? fm.removeItem(at: CaptureLaneFile.inFlightURL(forLane: final))
            report.discarded.append(name)
        }
        for name in plan.finish {
            let final = dir.appendingPathComponent(name)
            report.lanes[name] = CaptureLaneFile.finish(
                inFlight: CaptureLaneFile.inFlightURL(forLane: final), final: final, validFrames: nil
            )
        }
        if plan.writeMetadata {
            let metadata = UnfinishedMeeting.metadata(folderName: dir.lastPathComponent, fallback: now)
            if let data = try? UnfinishedMeeting.encodedMetadata(metadata),
               (try? data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)) != nil {
                report.wroteMetadata = true
            }
        }
        if plan.rebuildCombined {
            let mic = dir.appendingPathComponent(Recorder.micFileName)
            let system = dir.appendingPathComponent(Recorder.systemFileName)
            if Recorder.holdsAudio(mic) || Recorder.holdsAudio(system) {
                do {
                    report.combined = .rebuilt(seconds: try combine(dir))
                } catch is CancellationError {
                    report.combined = .cancelled
                } catch {
                    report.combined = .failed(error.localizedDescription)
                }
            } else {
                report.combined = .noAudio
            }
        }
        // Done unless the combine was stopped before its end. A lane that could
        // not be read keeps its in-flight file, which brings the folder back at
        // the next launch for one more (cheap) try.
        if report.combined != .cancelled, lock != nil, report.wroteMetadata || !plan.writeMetadata {
            unlink(markerURL.path)
            report.markerRemoved = true
        }
        return .recovered(report)
    }

    /// One lane as the snapshot needs it.
    private static func lane(named name: String, in dir: URL) -> UnfinishedMeeting.Lane {
        let final = dir.appendingPathComponent(name)
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        let attributes = try? FileManager.default.attributesOfItem(atPath: inFlight.path)
        return UnfinishedMeeting.Lane(
            fileName: name,
            inFlightBytes: (attributes?[.size] as? NSNumber)?.int64Value,
            inFlightModified: attributes?[.modificationDate] as? Date,
            finalReadable: Recorder.holdsAudio(final)
        )
    }
}
