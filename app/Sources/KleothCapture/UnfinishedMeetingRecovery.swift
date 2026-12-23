import AVFoundation
import Foundation
import KleothCore

/// The launch pass over meetings whose stop never finished
/// (`UnfinishedMeeting`, docs/plans/2026-12-07-unfinished-meetings.md): a
/// quit while one recorded, a crash, a kill, a power cut. For each folder
/// holding the marker or an in-flight lane, it finishes the lanes into
/// `mic.m4a` / `system.m4a`, writes a minimal `meta.json` when the stop wrote
/// none, combines `meeting.m4a`, and removes the marker — the state a normal
/// stop leaves. A folder whose marker is locked (a recording in progress on
/// this Mac) or names another Mac (a synced folder) is never touched.
///
/// File work only, one folder per call, safe off the main actor. The app
/// runs it at launch (`RecordingController`), one folder at a time on a
/// utility task, waiting while a capture runs, and before transcribing a
/// leftover the pass has not reached yet.
public enum UnfinishedMeetingRecovery {
    public enum CombineOutcome: Sendable, Equatable {
        /// `meeting.m4a` was already there and readable, and no lane was
        /// finished here.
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
        /// The marker was there under the pass's lock: the folder's stop never
        /// finished (a quit, a crash). A marker a finishing stop removed while
        /// the pass looked does not count.
        public var markerFound: Bool
        /// How each lane it rebuilt went, by file name (`mic.m4a`).
        public var lanes: [String: CaptureLaneFile.Outcome]
        /// Lanes whose in-flight file was dropped (already finished, or empty).
        public var discarded: [String]
        public var wroteMetadata: Bool
        public var combined: CombineOutcome
        public var markerRemoved: Bool
        /// The folder held nothing but the marker and empty lanes: removed.
        public var removedFolder: Bool
        /// A shorter `.m4a` kept aside before a longer in-flight lane was
        /// finished over its name: lane → the name it is kept under.
        public var setAside: [String: String] = [:]
        /// An in-flight file beside a readable `.m4a` when either could not
        /// be measured: kept under a name the pass never revisits, the `.m4a`
        /// left as the lane. Lane → that name.
        public var keptAside: [String: String] = [:]

        /// A lane's `.m4a` was written here.
        public var finishedLanes: Bool { lanes.values.contains(where: \.isFinished) }

        /// Lanes whose in-flight file is still there, unfinished: the meeting
        /// waits for them (no hand-off; Transcribe says so), and the next
        /// launch tries again.
        public var lanesLeftUnfinished: [String] {
            lanes.compactMap { name, outcome in
                if case .unreadable = outcome { return name }
                return nil
            }.sorted()
        }

        /// Lanes that can never be read (`CaptureLaneFile.Outcome.unusable`):
        /// lane → the name the in-flight file was kept under. The meeting
        /// goes on without them.
        public var lanesUnusable: [String: String] {
            lanes.reduce(into: [:]) { result, entry in
                if case .unusable(_, let keptAs) = entry.value { result[entry.key] = keptAs }
            }
        }
    }

    public enum Result: Sendable, Equatable {
        case notUnfinished
        case beingRecorded
        /// Another Mac's marker (a synced folder): never touched here.
        case otherMac
        case recovered(Report)
    }

    /// The `meeting-*` folders directly under `baseDir` that hold the marker
    /// or an in-flight lane, oldest first. Lists each folder (hidden files
    /// included); opens nothing.
    public static func candidates(in baseDir: URL) -> [URL] {
        MeetingAudioRepair.meetingFolders(in: baseDir).filter(isCandidate)
    }

    /// The lanes of `dir` that could never be read: lane → the name their
    /// in-flight file is kept under (`mic.recording.damaged.aac`), for each
    /// lane with that file and no `.m4a`. Two `stat`s a lane.
    public static func unusableLanes(in dir: URL) -> [String: String] {
        let fm = FileManager.default
        var lanes: [String: String] = [:]
        for lane in UnfinishedMeeting.laneFileNames {
            let damaged = UnfinishedMeeting.damagedFileName(forLane: lane, taken: [])
            guard fm.fileExists(atPath: dir.appendingPathComponent(damaged).path),
                  !fm.fileExists(atPath: dir.appendingPathComponent(lane).path) else { continue }
            lanes[lane] = damaged
        }
        return lanes
    }

    /// Whether the microphone was lost while the other side was recorded:
    /// nothing of it is in the folder. A file that may still hold some of it
    /// (in-flight, damaged, kept aside, or too big for a header alone) says no.
    public static func microphoneLost(in dir: URL) -> Bool {
        let fm = FileManager.default
        guard Recorder.holdsAudio(dir.appendingPathComponent(Recorder.systemFileName)) else { return false }
        func size(_ name: String) -> Int64 {
            ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let others = names.filter { $0.hasPrefix("mic.") && $0 != Recorder.micFileName }
        guard others.allSatisfy({ size($0) == 0 }) else { return false }
        if let mic = try? AVAudioFile(forReading: dir.appendingPathComponent(Recorder.micFileName)) { return mic.length == 0 }
        return size(Recorder.micFileName) <= headerOnlyBytes
    }

    /// The largest `.m4a` that can be a header with no sound after it.
    private static let headerOnlyBytes: Int64 = 4096

    /// Whether `dir` holds the marker or an in-flight lane (a listing only).
    public static func isCandidate(_ dir: URL) -> Bool {
        UnfinishedMeeting.isCandidate(fileNames: (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    }

    /// Finishes one folder, holding its marker's lock while it works.
    public static func recover(_ dir: URL, now: Date = Date()) -> Result {
        recover(dir, now: now, thisHost: UnfinishedMeeting.currentHostID,
                combine: MeetingAudioRepair.writeCombinedFile(in:), beforeLock: {})
    }

    /// The same, with this Mac's id, the combine, the instant between the
    /// marker's open and its lock, and the lock itself injectable (tests).
    static func recover(
        _ dir: URL, now: Date, thisHost: String?, combine: (URL) throws -> Double, beforeLock: () -> Void,
        lock: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) },
        finish: (URL, URL, Int64?) -> CaptureLaneFile.Outcome = CaptureLaneFile.finish(inFlight:final:validFrames:)
    ) -> Result {
        let fm = FileManager.default
        guard isCandidate(dir) else { return .notUnfinished }

        // The lock first, then the look: what the folder holds is read under
        // it, so a stop that finished meanwhile is seen as finished.
        let look = UnfinishedMeetingMarker.look(in: dir, thisHost: thisHost, beforeLock: beforeLock, lock: lock)
        let handle = look.handle
        defer { handle?.release() }

        let snapshot = UnfinishedMeeting.Snapshot(
            folderName: dir.lastPathComponent,
            marker: look.marker,
            lock: look.lock,
            lanes: UnfinishedMeeting.laneFileNames.map { lane(named: $0, in: dir) },
            otherFileNames: otherFileNames(in: dir),
            hasMetadata: fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path),
            combinedReadable: Recorder.holdsAudio(dir.appendingPathComponent(MeetingAudioRepair.combinedFileName))
        )
        let plan: UnfinishedMeeting.Plan
        switch UnfinishedMeeting.assess(snapshot, now: now) {
        case .notUnfinished:
            if look.madeByPass { handle?.remove() }
            return .notUnfinished
        case .beingRecorded:
            if look.madeByPass { handle?.remove() }
            return .beingRecorded
        case .otherMac:
            return .otherMac
        case .recover(let decided):
            plan = decided
        }

        let markerFound: Bool
        if case .present = look.marker { markerFound = true } else { markerFound = false }
        CaptureLaneFile.removeTemporaryFiles(in: dir)
        var report = Report(
            folder: dir.lastPathComponent, markerFound: markerFound, lanes: [:], discarded: [],
            wroteMetadata: false, combined: .notNeeded, markerRemoved: false, removedFolder: false
        )
        for name in plan.discardInFlight {
            let final = dir.appendingPathComponent(name)
            try? fm.removeItem(at: CaptureLaneFile.inFlightURL(forLane: final))
            report.discarded.append(name)
        }
        // Beside a readable `.m4a` that could not be compared with it: kept
        // under a name the pass never revisits, never deleted. Not renamed =
        // left as it is for the next launch.
        for name in plan.keepInFlightAside {
            let inFlight = CaptureLaneFile.inFlightURL(forLane: dir.appendingPathComponent(name))
            let taken = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            let kept = UnfinishedMeeting.keptFileName(forLane: name, taken: taken)
            if rename(inFlight.path, dir.appendingPathComponent(kept).path) == 0 {
                report.keptAside[name] = kept
            }
        }
        if plan.removeFolder {
            report.removedFolder = removeLeftoverFolder(dir)
            report.markerRemoved = report.removedFolder
            return .recovered(report)
        }
        for name in plan.finish {
            let final = dir.appendingPathComponent(name)
            // A shorter `.m4a` under the lane's name is kept aside first (a
            // hard link, else a copy: the finish then renames over the name),
            // and the aside name goes again if the finish fails.
            var aside: URL?
            if plan.setAsideFinal.contains(name) {
                let taken = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                let url = dir.appendingPathComponent(UnfinishedMeeting.setAsideFileName(forLane: name, taken: taken))
                if link(final.path, url.path) == 0 || (try? fm.copyItem(at: final, to: url)) != nil {
                    aside = url
                } else {
                    // Not kept: not written over either. The next launch tries again.
                    report.lanes[name] = .unreadable("the shorter \(name) could not be kept aside")
                    continue
                }
            }
            let outcome = finish(CaptureLaneFile.inFlightURL(forLane: final), final, nil)
            report.lanes[name] = outcome
            if let aside {
                if outcome.isFinished {
                    report.setAside[name] = aside.lastPathComponent
                } else {
                    try? fm.removeItem(at: aside)
                }
            }
        }
        if plan.writeMetadata {
            let metadata = UnfinishedMeeting.metadata(folderName: dir.lastPathComponent, fallback: now)
            if let data = try? UnfinishedMeeting.encodedMetadata(metadata),
               (try? data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)) != nil {
                report.wroteMetadata = true
            }
        }
        // Again whenever a lane was finished here (the stop's `meeting.m4a`
        // lacks it), but not for a lane that still could not be read.
        if plan.rebuildCombined, !snapshot.combinedReadable || report.finishedLanes {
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
        // Done unless the combine was stopped before its end, or the
        // meta.json it needed could not be written. The marker goes even
        // without its lock (a volume without `flock`: the lanes have been
        // quiet for the whole window), so it never brings the folder back. A
        // lane that could not be read keeps its in-flight file, which brings
        // the folder back at the next launch for one more (cheap) try.
        if report.combined != .cancelled, report.wroteMetadata || !plan.writeMetadata {
            report.markerRemoved = handle?.remove() ?? !fm.fileExists(atPath: dir.appendingPathComponent(UnfinishedMeeting.markerFileName).path)
        }
        return .recovered(report)
    }

    /// One lane as the snapshot needs it.
    private static func lane(named name: String, in dir: URL) -> UnfinishedMeeting.Lane {
        let final = dir.appendingPathComponent(name)
        let inFlight = CaptureLaneFile.inFlightURL(forLane: final)
        let attributes = try? FileManager.default.attributesOfItem(atPath: inFlight.path)
        let finalAttributes = try? FileManager.default.attributesOfItem(atPath: final.path)
        let finalReadable = Recorder.holdsAudio(final)
        // Both there: which holds more SECONDS decides (`UnfinishedMeeting.Lane.besideFinal`).
        var finalSeconds: Double?
        var inFlightSeconds: Double?
        if finalReadable, attributes != nil {
            if let file = try? AVAudioFile(forReading: final), file.processingFormat.sampleRate > 0 {
                finalSeconds = Double(file.length) / file.processingFormat.sampleRate
            }
            inFlightSeconds = CaptureLaneFile.audioSeconds(inFlight: inFlight)
        }
        return UnfinishedMeeting.Lane(
            fileName: name,
            inFlightBytes: (attributes?[.size] as? NSNumber)?.int64Value,
            inFlightModified: attributes?[.modificationDate] as? Date,
            finalBytes: (finalAttributes?[.size] as? NSNumber)?.int64Value,
            finalReadable: finalReadable,
            finalSeconds: finalSeconds,
            inFlightSeconds: inFlightSeconds
        )
    }

    /// What Kleoth notes about a meeting: no reason to keep a folder.
    private static let statusFileNames: Set<String> = [MeetingStatusStore.fileName, MeetingStatusStore.lockName]

    /// The folder's names other than the marker, the lanes' files, the status
    /// files and a finish's temporary files.
    private static func otherFileNames(in dir: URL) -> [String] {
        let laneNames = Set(UnfinishedMeeting.laneFileNames + UnfinishedMeeting.laneFileNames.map(UnfinishedMeeting.inFlightFileName(forLane:)))
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { name in
            name != UnfinishedMeeting.markerFileName && !laneNames.contains(name) && !statusFileNames.contains(name)
                && !name.hasPrefix(CaptureLaneFile.temporaryPrefix)
        }.sorted()
    }

    /// Removes a folder that holds only the marker, the status files and empty lane files —
    /// checked again name by name, so nothing else is ever deleted.
    private static func removeLeftoverFolder(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let laneNames = Set(UnfinishedMeeting.laneFileNames + UnfinishedMeeting.laneFileNames.map(UnfinishedMeeting.inFlightFileName(forLane:)))
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names {
            let url = dir.appendingPathComponent(name)
            let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
            let removable = name == UnfinishedMeeting.markerFileName || statusFileNames.contains(name) || (laneNames.contains(name) && size == 0)
            guard removable else { return false }
        }
        for name in names { unlink(dir.appendingPathComponent(name).path) }
        return rmdir(dir.path) == 0
    }
}
