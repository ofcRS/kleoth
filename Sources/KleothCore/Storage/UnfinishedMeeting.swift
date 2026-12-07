import Foundation

/// A meeting folder whose stop never finished: the app quit while it
/// recorded (and the combine did not finish in the quit's budget), crashed,
/// was killed, or the Mac lost power. Design:
/// docs/plans/2026-12-07-unfinished-meetings.md.
///
/// While a meeting records, each lane is written as ADTS AAC under its
/// in-flight name (`mic.recording.aac`, `system.recording.aac`). Every ADTS
/// frame carries its own header, so a lane cut anywhere still reads up to its
/// last whole frame; an `.m4a` keeps its index (`moov`) at the END, and one
/// cut before it cannot be opened at all (0.7.0 lost a meeting that way). The
/// stop packet-copies each lane into `mic.m4a` / `system.m4a` — bit-identical
/// to writing the `.m4a` directly — and removes the in-flight file, so after a
/// normal stop the folder holds exactly what it always did.
///
/// The hidden, empty ``markerFileName`` marks the folder from the start of a
/// recording until its stop has finished (lanes, `meta.json`, the hand-off to
/// transcription). The recording process holds an advisory `flock` on it for
/// all that time, so the launch pass tells a live capture — in this process
/// or another, a development build beside the installed app — from a dead
/// one: the kernel drops a dead process's lock. A quit leaves the marker on
/// purpose, so the next launch finishes the stop (and transcribes, with
/// auto-transcribe on).
///
/// Pure: names and decisions. The file work is `UnfinishedMeetingRecovery`
/// (KleothCapture).
public enum UnfinishedMeeting {
    /// The marker, hidden in the meeting folder.
    public static let markerFileName = ".recording"

    /// What an in-flight lane's name ends with.
    public static let inFlightSuffix = ".recording.aac"

    /// The lane files a meeting's stop leaves, in the order the pass works.
    public static let laneFileNames = ["mic.m4a", "system.m4a"]

    /// A lane whose in-flight file changed this recently may still be written
    /// by a process the pass cannot see (no marker to lock): it is left alone.
    /// A capture writes every few hundred milliseconds, even in silence (the
    /// system tap delivers every IO cycle).
    public static let liveWriteWindow: TimeInterval = 60

    /// `mic.m4a` → `mic.recording.aac`.
    public static func inFlightFileName(forLane laneFileName: String) -> String {
        (laneFileName as NSString).deletingPathExtension + inFlightSuffix
    }

    /// `mic.recording.aac` → `mic.m4a`; nil for any other name.
    public static func laneFileName(forInFlight name: String) -> String? {
        laneFileNames.first { inFlightFileName(forLane: $0) == name }
    }

    /// Whether a folder holding `fileNames` (hidden ones included) is one for
    /// the pass to look at: the marker, or an in-flight lane.
    public static func isCandidate(fileNames: [String]) -> Bool {
        fileNames.contains { $0 == markerFileName || laneFileName(forInFlight: $0) != nil }
    }

    // MARK: - The look at a folder

    /// The marker's lock as the pass found it.
    public enum LockState: Sendable, Equatable {
        /// The pass holds it now: whoever recorded is gone.
        case acquired
        /// Another holder: a recording in progress.
        case busy
        /// It could not be taken (a volume without `flock`, a folder Kleoth
        /// cannot write): proves nothing either way.
        case unavailable
    }

    /// One lane of the folder.
    public struct Lane: Sendable, Equatable {
        /// `mic.m4a` or `system.m4a`.
        public var fileName: String
        /// The in-flight file's size; nil when there is none.
        public var inFlightBytes: Int64?
        public var inFlightModified: Date?
        /// The finished `.m4a` is there and opens with audio in it.
        public var finalReadable: Bool

        public init(fileName: String, inFlightBytes: Int64?, inFlightModified: Date?, finalReadable: Bool) {
            self.fileName = fileName
            self.inFlightBytes = inFlightBytes
            self.inFlightModified = inFlightModified
            self.finalReadable = finalReadable
        }
    }

    /// What the pass read in one folder.
    public struct Snapshot: Sendable, Equatable {
        public var folderName: String
        /// The marker was there before the pass looked (it creates one to
        /// lock while it works).
        public var markerExisted: Bool
        public var lock: LockState
        public var lanes: [Lane]
        public var hasMetadata: Bool
        /// `meeting.m4a` is there and opens with audio in it.
        public var combinedReadable: Bool

        public init(
            folderName: String, markerExisted: Bool, lock: LockState, lanes: [Lane],
            hasMetadata: Bool, combinedReadable: Bool
        ) {
            self.folderName = folderName
            self.markerExisted = markerExisted
            self.lock = lock
            self.lanes = lanes
            self.hasMetadata = hasMetadata
            self.combinedReadable = combinedReadable
        }
    }

    /// What to do in a folder, in order.
    public struct Plan: Sendable, Equatable {
        /// Lanes to rebuild from their in-flight file.
        public var finish: [String]
        /// Lanes whose in-flight file goes: the `.m4a` is already finished, or
        /// the in-flight file holds no byte.
        public var discardInFlight: [String]
        /// No `meta.json`: write ``minimalMetadata(folderName:)``.
        public var writeMetadata: Bool
        /// `meeting.m4a` is missing or unreadable: combine it once the lanes
        /// are done, when one holds audio.
        public var rebuildCombined: Bool

        public init(finish: [String], discardInFlight: [String], writeMetadata: Bool, rebuildCombined: Bool) {
            self.finish = finish
            self.discardInFlight = discardInFlight
            self.writeMetadata = writeMetadata
            self.rebuildCombined = rebuildCombined
        }

        /// Only the marker is left to remove.
        public var isEmpty: Bool { finish.isEmpty && discardInFlight.isEmpty && !writeMetadata && !rebuildCombined }
    }

    public enum Verdict: Sendable, Equatable {
        /// No marker, no in-flight lane: a finished meeting.
        case notUnfinished
        /// A recording may be writing it now: never touched.
        case beingRecorded
        case recover(Plan)
    }

    /// The pass's decision for one folder.
    ///
    /// The marker's lock is the proof: held = live, taken by the pass = dead,
    /// however fresh the files. Without a marker to trust (none was there, or
    /// it cannot be locked) an in-flight lane changed within
    /// ``liveWriteWindow`` may still be written: left for a later launch.
    public static func assess(_ snapshot: Snapshot, now: Date) -> Verdict {
        let inFlight = snapshot.lanes.filter { $0.inFlightBytes != nil }
        guard snapshot.markerExisted || !inFlight.isEmpty else { return .notUnfinished }
        if snapshot.lock == .busy { return .beingRecorded }
        let lockProvesDead = snapshot.markerExisted && snapshot.lock == .acquired
        if !lockProvesDead, inFlight.contains(where: { lane in
            guard let modified = lane.inFlightModified else { return false }
            return now.timeIntervalSince(modified) < liveWriteWindow
        }) {
            return .beingRecorded
        }
        var finish: [String] = []
        var discard: [String] = []
        for lane in inFlight {
            if lane.finalReadable || lane.inFlightBytes == 0 {
                discard.append(lane.fileName)
            } else {
                finish.append(lane.fileName)
            }
        }
        return .recover(Plan(
            finish: finish,
            discardInFlight: discard,
            writeMetadata: !snapshot.hasMetadata,
            rebuildCombined: !snapshot.combinedReadable
        ))
    }

    // MARK: - Metadata

    /// The `meta.json` a recovered meeting gets when its stop never wrote one:
    /// the start from the folder's name, a placeholder title (a summary may
    /// replace it, a transcription's calendar look-up too), no participants,
    /// no context (where it happened was only known in the process that died).
    /// `consent_acknowledged` is true: a recording starts only once the notice
    /// is acknowledged. Nil for a name that holds no start.
    public static func minimalMetadata(folderName: String) -> MeetingMetadata? {
        guard let started = MeetingLibrary.folderDate(folderName) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return MeetingMetadata(
            title: MeetingNaming.placeholderTitle(service: nil, startedAt: started),
            date: MeetingLibrary.dayString(started),
            startedAt: iso.string(from: started),
            participants: [],
            consentAcknowledged: true
        )
    }

    /// ``minimalMetadata(folderName:)``, or for a folder whose name holds no
    /// start (renamed by hand) a title from the name and `fallback`'s day.
    public static func metadata(folderName: String, fallback: Date) -> MeetingMetadata {
        minimalMetadata(folderName: folderName) ?? MeetingMetadata(
            title: "Recording · \(folderName)",
            date: MeetingLibrary.dayString(fallback),
            participants: [],
            consentAcknowledged: true
        )
    }

    /// `meta.json`'s bytes, encoded as every other writer does
    /// (`MeetingStore.makeEncoder()`: snake_case, sorted, pretty).
    public static func encodedMetadata(_ metadata: MeetingMetadata) throws -> Data {
        try MeetingStore.makeEncoder().encode(metadata)
    }
}

/// The marker of a meeting being recorded (``UnfinishedMeeting``): made and
/// locked when the recording starts, held until its stop has finished.
/// `finish()` removes it; `release()` (or the process ending) leaves the file
/// for the launch pass. Main-actor use only in the app; `@unchecked Sendable`
/// like ``AfterMeetingLock``, whose `flock` it uses.
public final class UnfinishedMeetingMarker: @unchecked Sendable {
    public let url: URL
    private var lock: AfterMeetingLock?

    private init(url: URL, lock: AfterMeetingLock?) {
        self.url = url
        self.lock = lock
    }

    /// Makes and locks the marker in `directory`. Nil when it cannot be made
    /// (the recording goes on: the pass then judges by the lanes' age) or is
    /// already held (never for a fresh folder).
    public static func begin(in directory: URL) -> UnfinishedMeetingMarker? {
        let url = directory.appendingPathComponent(UnfinishedMeeting.markerFileName)
        switch AfterMeetingLock.tryLock(url) {
        case .acquired(let lock): return UnfinishedMeetingMarker(url: url, lock: lock)
        case .busy, .unavailable: return nil
        }
    }

    /// The stop has finished: the marker goes.
    public func finish() {
        guard lock != nil else { return }
        unlink(url.path)
        release()
    }

    /// The stop has not finished: the file stays for the launch pass.
    public func release() {
        lock?.release()
        lock = nil
    }

    deinit { lock?.release() }
}
