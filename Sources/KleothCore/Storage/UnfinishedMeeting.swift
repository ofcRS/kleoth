import Foundation
import CryptoKit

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
/// The hidden ``markerFileName`` marks the folder from the start of a
/// recording until its stop has finished (lanes, `meta.json`, the hand-off to
/// transcription). It names the Mac that records (``hostID(hardwareUUID:)``,
/// a hash) and that process holds an advisory `flock` on it for all that
/// time. A lock is only seen on the Mac that took it: in a meetings folder
/// synced between Macs, another Mac's live recording looks unlocked here, so a
/// marker of another Mac is never touched, however old. On this Mac a free
/// lock proves the recording process is gone (the kernel drops a dead
/// process's lock). A quit leaves the marker on purpose, so the next launch
/// finishes the stop (and transcribes, with auto-transcribe on).
///
/// Pure: names and decisions, plus the marker file itself
/// (``UnfinishedMeetingMarker``). The lane work is `UnfinishedMeetingRecovery`
/// (KleothCapture).
public enum UnfinishedMeeting {
    /// The marker, hidden in the meeting folder.
    public static let markerFileName = ".recording"

    /// What an in-flight lane's name ends with.
    public static let inFlightSuffix = ".recording.aac"

    /// What a damaged lane's kept source ends with (`mic.recording.damaged.aac`):
    /// not an in-flight name, so the pass never comes back to it.
    public static let damagedSuffix = ".recording.damaged"

    /// The lane files a meeting's stop leaves, in the order the pass works.
    public static let laneFileNames = ["mic.m4a", "system.m4a"]

    /// A lane whose in-flight file changed this recently may still be written
    /// by a process the pass cannot see (no marker to trust): it is left
    /// alone. A capture writes every few hundred milliseconds, even in silence
    /// (the system tap delivers every IO cycle).
    public static let liveWriteWindow: TimeInterval = 60

    /// `mic.m4a` → `mic.recording.aac`.
    public static func inFlightFileName(forLane laneFileName: String) -> String {
        (laneFileName as NSString).deletingPathExtension + inFlightSuffix
    }

    /// `mic.recording.aac` → `mic.m4a`; nil for any other name.
    public static func laneFileName(forInFlight name: String) -> String? {
        laneFileNames.first { inFlightFileName(forLane: $0) == name }
    }

    /// Where a lane's source is kept when its finish had to skip damaged
    /// bytes: `mic.recording.damaged.aac`, or `…damaged-2.aac` and up when
    /// `taken` already holds that name.
    public static func damagedFileName(forLane laneFileName: String, taken: Set<String>) -> String {
        numbered((laneFileName as NSString).deletingPathExtension + damagedSuffix, ".aac", taken: taken)
    }

    /// The name a shorter `mic.m4a` is kept under when the pass finishes a
    /// longer in-flight lane over it: `mic.before-recovery.m4a`, then `-2`…
    public static func setAsideFileName(forLane laneFileName: String, taken: Set<String>) -> String {
        numbered((laneFileName as NSString).deletingPathExtension + ".before-recovery", ".m4a", taken: taken)
    }

    /// The name an in-flight file is kept under when a readable `.m4a` is
    /// beside it and either could not be measured: `mic.recording.kept.aac`,
    /// then `-2`… Not an in-flight name: the pass never comes back to it.
    public static func keptFileName(forLane laneFileName: String, taken: Set<String>) -> String {
        numbered((laneFileName as NSString).deletingPathExtension + ".recording.kept", ".aac", taken: taken)
    }

    private static func numbered(_ stem: String, _ ext: String, taken: Set<String>) -> String {
        var name = stem + ext
        var number = 2
        while taken.contains(name) {
            name = "\(stem)-\(number)\(ext)"
            number += 1
        }
        return name
    }

    /// Whether a folder holding `fileNames` (hidden ones included) is one for
    /// the pass to look at: the marker, or an in-flight lane.
    public static func isCandidate(fileNames: [String]) -> Bool {
        fileNames.contains { $0 == markerFileName || laneFileName(forInFlight: $0) != nil }
    }

    // MARK: - Which Mac

    /// The marker's name for a Mac: 16 hex digits of a SHA-256 of its
    /// hardware UUID, so a meetings folder synced to other Macs (or shared)
    /// never carries the UUID itself.
    public static func hostID(hardwareUUID: String) -> String {
        let digest = SHA256.hash(data: Data("dev.kleoth.recording-host:\(hardwareUUID.uppercased())".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// This Mac's ``hostID(hardwareUUID:)``; nil when the hardware UUID
    /// cannot be read (the marker then names no Mac and is judged by the
    /// lanes' age, as an unreadable one).
    public static let currentHostID: String? = {
        var uuid = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 2, tv_nsec: 0)
        let status = uuid.withUnsafeMutableBufferPointer { gethostuuid($0.baseAddress, &wait) }
        guard status == 0, uuid.contains(where: { $0 != 0 }) else { return nil }
        let text = NSUUID(uuidBytes: uuid).uuidString
        return hostID(hardwareUUID: text)
    }()

    /// The marker's bytes: `{"host":"…","version":1}`, or no host when
    /// `host` is nil.
    public static func markerData(host: String?) -> Data {
        var object: [String: Any] = ["version": 1]
        if let host { object["host"] = host }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return data + Data("\n".utf8)
    }

    /// Who made a marker holding `data`, as seen from `thisHost`.
    public static func owner(ofMarker data: Data, thisHost: String?) -> MarkerOwner {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let host = object["host"] as? String, !host.isEmpty, let thisHost else { return .unknown }
        return host == thisHost ? .thisMac : .otherMac
    }

    // MARK: - The look at a folder

    /// Who made a marker.
    public enum MarkerOwner: Sendable, Equatable {
        case thisMac
        /// Another Mac: its lock cannot be seen from here.
        case otherMac
        /// Empty, unreadable, or naming no Mac.
        case unknown
    }

    /// The marker as the pass found it, AFTER taking (or failing to take) its
    /// lock: a marker a finishing stop removed meanwhile reads as absent.
    public enum Marker: Sendable, Equatable {
        case absent
        case present(owner: MarkerOwner, modified: Date?)
    }

    /// The marker's lock as the pass found it.
    public enum LockState: Sendable, Equatable {
        /// The pass holds it now: whoever recorded on this Mac is gone.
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
        /// The finished `.m4a`'s size; nil when there is none.
        public var finalBytes: Int64?
        /// The finished `.m4a` is there and opens with audio in it.
        public var finalReadable: Bool
        /// When BOTH files are there: the seconds of audio each holds (the
        /// `.m4a`'s length at its own rate; the in-flight file's whole frames
        /// less the encoder's priming, at its header's rate). Nil when it
        /// could not be measured (an in-flight file with no frame in it
        /// included). Seconds, never frames: an `.m4a` made elsewhere may be
        /// at another rate.
        public var finalSeconds: Double?
        public var inFlightSeconds: Double?

        public init(
            fileName: String, inFlightBytes: Int64?, inFlightModified: Date?, finalBytes: Int64? = nil,
            finalReadable: Bool, finalSeconds: Double? = nil, inFlightSeconds: Double? = nil
        ) {
            self.fileName = fileName
            self.inFlightBytes = inFlightBytes
            self.inFlightModified = inFlightModified
            self.finalBytes = finalBytes
            self.finalReadable = finalReadable
            self.finalSeconds = finalSeconds
            self.inFlightSeconds = inFlightSeconds
        }

        /// How short an `.m4a` may be and still hold the whole in-flight
        /// lane: the last frame a cut lane's finish drops, and its padding
        /// (two packets: 0.128 s at 16 kHz, the slowest lane rate).
        public static let holdsWholeLaneTolerance: TimeInterval = 0.15

        /// What a readable `.m4a` beside an in-flight file with bytes in it
        /// comes to.
        enum BesideFinal: Equatable {
            /// It holds all of the lane (a finish cut between its rename and
            /// its removal of the in-flight file, or a whole copy): the
            /// in-flight file goes.
            case holdsAll
            /// Shorter: the in-flight lane is finished over it, kept aside.
            case shorter
            /// Either could not be measured: the `.m4a` stays the lane, the
            /// in-flight file is kept aside — neither is deleted.
            case unmeasured
        }

        /// Nil when there is no readable `.m4a` or no in-flight byte.
        var besideFinal: BesideFinal? {
            guard finalReadable, (inFlightBytes ?? 0) > 0 else { return nil }
            guard let finalSeconds, let inFlightSeconds else { return .unmeasured }
            return finalSeconds >= inFlightSeconds - Self.holdsWholeLaneTolerance ? .holdsAll : .shorter
        }

        /// Holds something to keep: a finished lane, or in-flight bytes.
        var holdsBytes: Bool { (inFlightBytes ?? 0) > 0 || finalReadable || (finalBytes ?? 0) > 0 }
    }

    /// What the pass read in one folder.
    public struct Snapshot: Sendable, Equatable {
        public var folderName: String
        public var marker: Marker
        public var lock: LockState
        public var lanes: [Lane]
        /// Every other name in the folder (not the marker, not a lane's
        /// in-flight or finished file, not a finish's temporary file).
        public var otherFileNames: [String]
        public var hasMetadata: Bool
        /// `meeting.m4a` is there and opens with audio in it.
        public var combinedReadable: Bool

        public init(
            folderName: String, marker: Marker, lock: LockState, lanes: [Lane], otherFileNames: [String],
            hasMetadata: Bool, combinedReadable: Bool
        ) {
            self.folderName = folderName
            self.marker = marker
            self.lock = lock
            self.lanes = lanes
            self.otherFileNames = otherFileNames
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
        /// No `meta.json` and a lane holds something: write
        /// ``minimalMetadata(folderName:)``.
        public var writeMetadata: Bool
        /// Combine `meeting.m4a` once the lanes are done (when one holds
        /// audio): it is missing or unreadable, or a lane is finished here —
        /// one built at the stop lacked it.
        public var rebuildCombined: Bool
        /// The folder holds nothing but the marker and empty lane files (a
        /// recording stopped in its first instant): it goes, with no
        /// `meta.json` and no History row.
        public var removeFolder: Bool
        /// Lanes in `finish` whose readable `.m4a` is SHORTER than the
        /// in-flight file: it is kept aside (``setAsideFileName(forLane:taken:)``)
        /// before the longer one is finished over its name, never deleted.
        public var setAsideFinal: [String]
        /// Lanes whose readable `.m4a` stays the lane while its in-flight file
        /// (with bytes in it) is kept under ``keptFileName(forLane:taken:)``:
        /// either length could not be measured. Nothing deleted.
        public var keepInFlightAside: [String]

        public init(
            finish: [String], discardInFlight: [String], writeMetadata: Bool, rebuildCombined: Bool,
            removeFolder: Bool = false, setAsideFinal: [String] = [], keepInFlightAside: [String] = []
        ) {
            self.finish = finish
            self.discardInFlight = discardInFlight
            self.writeMetadata = writeMetadata
            self.rebuildCombined = rebuildCombined
            self.removeFolder = removeFolder
            self.setAsideFinal = setAsideFinal
            self.keepInFlightAside = keepInFlightAside
        }

        /// Only the marker is left to remove.
        public var isEmpty: Bool {
            finish.isEmpty && discardInFlight.isEmpty && keepInFlightAside.isEmpty && !writeMetadata
                && !rebuildCombined && !removeFolder
        }
    }

    public enum Verdict: Sendable, Equatable {
        /// No marker, no in-flight lane: a finished meeting.
        case notUnfinished
        /// A recording may be writing it now: never touched.
        case beingRecorded
        /// Another Mac's marker: that Mac finishes it (a synced folder). Never
        /// touched here, however old.
        case otherMac
        case recover(Plan)
    }

    /// The pass's decision for one folder.
    ///
    /// Another Mac's marker: never touched. A held lock: live. This Mac's
    /// marker with its lock taken by the pass: dead, however fresh the files.
    /// Anything else (no marker, one that names no Mac, a lock that cannot be
    /// taken) proves nothing: an in-flight lane or the marker changed within
    /// ``liveWriteWindow`` means someone may still be writing, and the folder
    /// waits for a later launch.
    public static func assess(_ snapshot: Snapshot, now: Date) -> Verdict {
        let inFlight = snapshot.lanes.filter { $0.inFlightBytes != nil }
        var markerModified: Date?
        switch snapshot.marker {
        case .absent:
            guard !inFlight.isEmpty else { return .notUnfinished }
        case .present(.otherMac, _):
            return .otherMac
        case .present(_, let modified):
            markerModified = modified
        }
        if snapshot.lock == .busy { return .beingRecorded }
        let provenDead = snapshot.marker.isThisMac && snapshot.lock == .acquired
        if !provenDead {
            let activity = inFlight.compactMap(\.inFlightModified) + [markerModified].compactMap { $0 }
            if activity.contains(where: { now.timeIntervalSince($0) < liveWriteWindow }) {
                return .beingRecorded
            }
        }
        var finish: [String] = []
        var discard: [String] = []
        var setAside: [String] = []
        var keepAside: [String] = []
        for lane in inFlight {
            if lane.inFlightBytes == 0 {
                discard.append(lane.fileName)
                continue
            }
            switch lane.besideFinal {
            case .holdsAll:
                discard.append(lane.fileName)
            case .unmeasured:
                keepAside.append(lane.fileName)
            case .shorter:
                // A shorter `.m4a` someone left: kept, not written over.
                finish.append(lane.fileName)
                setAside.append(lane.fileName)
            case nil:
                finish.append(lane.fileName)
            }
        }
        let holdsSomething = snapshot.lanes.contains(where: \.holdsBytes)
        guard holdsSomething else {
            // A recording stopped before a frame: nothing to list.
            let leftoversOnly = !snapshot.hasMetadata && snapshot.otherFileNames.isEmpty
            return .recover(Plan(
                finish: [], discardInFlight: discard, writeMetadata: false, rebuildCombined: false,
                removeFolder: leftoversOnly
            ))
        }
        return .recover(Plan(
            finish: finish,
            discardInFlight: discard,
            writeMetadata: !snapshot.hasMetadata,
            rebuildCombined: !snapshot.combinedReadable || !finish.isEmpty,
            setAsideFinal: setAside,
            keepInFlightAside: keepAside
        ))
    }

    // MARK: - The hand-off to transcription

    /// What the pass hands on after finishing a folder.
    public enum HandOff: Sendable, Equatable {
        case none
        /// Queue it as the stop would have (auto-transcribe on).
        case transcribe
        /// The second and last hand-off, once a lane is finished here after
        /// the first: it has a transcript made without that lane (transcribe
        /// it again, on device, the current transcript archived first when it
        /// is a cloud one), or the first hand-off's transcript never came (a
        /// failure, a quit: queued as `.transcribe` is).
        case transcribeAgain
    }

    /// The hand-off for a folder the pass finished: only with auto-transcribe
    /// on, only when the pass did what a stop never got to (the marker was
    /// there, it wrote `meta.json`, or it finished a lane), never while a
    /// lane is still left unfinished (`lanesLeftUnfinished`: a transcript of
    /// the other lane alone would say nothing of the missing side — 0.7.1
    /// made one; it waits for a later launch that finishes it), and each
    /// kind at most once per meeting (`alreadyHandedOff`: recorded by the
    /// app, whatever came of it, so a meeting is never queued at two
    /// launches; a `.transcribeAgain` once a lane is finished later is its
    /// own entry, ``handOffRecord(path:kind:)``).
    public static func handOff(
        markerFound: Bool, wroteMetadata: Bool, finishedLanes: Bool, lanesLeftUnfinished: Bool,
        autoTranscribe: Bool, alreadyHandedOff: (HandOff) -> Bool, hasTranscript: Bool
    ) -> HandOff {
        guard autoTranscribe, !lanesLeftUnfinished, markerFound || wroteMetadata || finishedLanes else { return .none }
        if !hasTranscript, !alreadyHandedOff(.transcribe) { return .transcribe }
        // A lane finished here after the first hand-off: one more, whether
        // that one made a transcript without the lane or none at all. Nothing
        // finished here: never a second (a hand-off that crashes never loops).
        if finishedLanes, !alreadyHandedOff(.transcribeAgain) { return .transcribeAgain }
        return .none
    }

    /// The hand-off record's entry for `kind` of the meeting folder at `path`
    /// (UserDefaults `dev.kleoth.unfinishedMeetingHandOff`). `.transcribe` is
    /// the path itself (what 0.7.1 recorded); `.transcribeAgain` has its own,
    /// so a meeting 0.7.1 transcribed from one lane is transcribed again once
    /// the other is finished.
    public static func handOffRecord(path: String, kind: HandOff) -> String {
        kind == .transcribeAgain ? path + againSuffix : path
    }

    /// The folder path of a hand-off record's entry: only a trailing `#again`
    /// comes off (a folder's path may hold a `#` of its own).
    public static func handOffRecordPath(_ entry: String) -> String {
        entry.hasSuffix(againSuffix) ? String(entry.dropLast(againSuffix.count)) : entry
    }

    private static let againSuffix = "#again"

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

    // MARK: - Interrupted before 0.7.1

    /// What the History says about a lane or `meeting.m4a` cut before its
    /// index by 0.7.0 or earlier (a quit, crash or kill while it recorded):
    /// no Apple framework can open it, and no frame boundary can be found
    /// without decoding the AAC bitstream, so Kleoth cannot rebuild it.
    public static let interruptedBefore071Message =
        "The recording was interrupted before 0.7.1 and its audio file is incomplete."
}

extension UnfinishedMeeting.Marker {
    var isThisMac: Bool {
        if case .present(.thisMac, _) = self { return true }
        return false
    }
}

/// The marker file of a meeting folder (``UnfinishedMeeting``): made and
/// locked when a recording starts and held until its stop has finished; or
/// found and locked by the launch pass. `finish()` removes it (only if the
/// name still points at this file); `release()` (or the process ending)
/// leaves it for the launch pass. Main-actor use only in the app.
public final class UnfinishedMeetingMarker: @unchecked Sendable {
    public let url: URL
    private var descriptor: Int32
    private var locked: Bool
    private let device: dev_t
    private let inode: ino_t

    private init(url: URL, descriptor: Int32, locked: Bool, device: dev_t, inode: ino_t) {
        self.url = url
        self.descriptor = descriptor
        self.locked = locked
        self.device = device
        self.inode = inode
    }

    /// Makes and locks the marker in `directory`, naming this Mac. Nil when
    /// it cannot be made or locked — and then NO file is left behind (the
    /// recording goes on; the pass judges the folder by the lanes' age).
    public static func begin(in directory: URL) -> UnfinishedMeetingMarker? {
        begin(in: directory, host: UnfinishedMeeting.currentHostID)
    }

    /// `lock` is `flock(fd, LOCK_EX | LOCK_NB)`; tests make it fail.
    static func begin(
        in directory: URL, host: String?, lock: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) }
    ) -> UnfinishedMeetingMarker? {
        let url = directory.appendingPathComponent(UnfinishedMeeting.markerFileName)
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var status = lock(fd)
        while status != 0, errno == EINTR { status = lock(fd) }
        guard status == 0 else {
            close(fd)
            unlink(url.path)
            return nil
        }
        let data = UnfinishedMeeting.markerData(host: host)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        fsync(fd)
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            flock(fd, LOCK_UN)
            close(fd)
            unlink(url.path)
            return nil
        }
        return UnfinishedMeetingMarker(url: url, descriptor: fd, locked: true, device: info.st_dev, inode: info.st_ino)
    }

    /// The pass's look at `directory`'s marker, taken under its lock: the
    /// marker as it is AFTER the lock (a stop that finished meanwhile removed
    /// it: absent), and the handle to remove it with. With no marker there,
    /// the pass makes and locks one of its own (naming no Mac) so a second
    /// pass, or a recording that starts, finds the folder held;
    /// `madeByPass` says so. A lock that cannot be had leaves no file made
    /// here.
    public struct Look {
        public var marker: UnfinishedMeeting.Marker
        public var lock: UnfinishedMeeting.LockState
        /// Open on the marker (locked or not); nil when none could be opened.
        public var handle: UnfinishedMeetingMarker?
        public var madeByPass: Bool
    }

    public static func look(in directory: URL, thisHost: String? = UnfinishedMeeting.currentHostID) -> Look {
        look(in: directory, thisHost: thisHost, beforeLock: {})
    }

    /// `beforeLock` runs between opening the marker and locking it (tests:
    /// a stop finishing in that instant); `lock` is `flock(fd, LOCK_EX |
    /// LOCK_NB)` (tests: a volume without locks).
    public static func look(
        in directory: URL, thisHost: String?, beforeLock: () -> Void,
        lock: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) }
    ) -> Look {
        let url = directory.appendingPathComponent(UnfinishedMeeting.markerFileName)
        for _ in 0..<4 {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                if errno == ENOENT {
                    // Names no Mac: a pass that dies holding it proves nothing
                    // about the lanes, which are then judged by their age.
                    if let own = begin(in: directory, host: nil, lock: lock) {
                        return Look(marker: .absent, lock: .acquired, handle: own, madeByPass: true)
                    }
                    if errno == EEXIST { continue }   // one appeared meanwhile: look again
                    return Look(marker: .absent, lock: .unavailable, handle: nil, madeByPass: false)
                }
                // There, but not openable: it names no Mac this pass can read.
                var info = stat()
                let modified = lstat(url.path, &info) == 0 ? Self.date(info.st_mtimespec) : nil
                return Look(marker: .present(owner: .unknown, modified: modified), lock: .unavailable, handle: nil, madeByPass: false)
            }
            beforeLock()
            var status = lock(fd)
            while status != 0, errno == EINTR { status = lock(fd) }
            let lockError = status == 0 ? 0 : errno
            var opened = stat()
            var named = stat()
            guard fstat(fd, &opened) == 0 else {
                close(fd)
                return Look(marker: .present(owner: .unknown, modified: nil), lock: .unavailable, handle: nil, madeByPass: false)
            }
            // The name must still point at the file locked: a stop that
            // finished between the open and the lock unlinked it first.
            guard lstat(url.path, &named) == 0, named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else {
                if status == 0 { flock(fd, LOCK_UN) }
                close(fd)
                continue
            }
            let owner = UnfinishedMeeting.owner(ofMarker: Self.contents(of: fd), thisHost: thisHost)
            let modified = Self.date(opened.st_mtimespec)
            let lockState: UnfinishedMeeting.LockState =
                status == 0 ? .acquired : (lockError == EWOULDBLOCK ? .busy : .unavailable)
            if lockState == .busy {
                close(fd)
                return Look(marker: .present(owner: owner, modified: modified), lock: .busy, handle: nil, madeByPass: false)
            }
            let handle = UnfinishedMeetingMarker(
                url: url, descriptor: fd, locked: lockState == .acquired, device: opened.st_dev, inode: opened.st_ino
            )
            return Look(marker: .present(owner: owner, modified: modified), lock: lockState, handle: handle, madeByPass: false)
        }
        return Look(marker: .present(owner: .unknown, modified: nil), lock: .unavailable, handle: nil, madeByPass: false)
    }

    /// The stop has finished: the marker goes (only if its name still points
    /// at this file), then the lock.
    public func finish() {
        remove()
        release()
    }

    /// Removes the marker if its name still points at this file. Works
    /// without the lock too (the pass, on a volume without `flock`, once the
    /// lanes have gone quiet).
    @discardableResult
    public func remove() -> Bool {
        guard descriptor >= 0 else { return false }
        var named = stat()
        guard lstat(url.path, &named) == 0, named.st_dev == device, named.st_ino == inode else { return false }
        return unlink(url.path) == 0
    }

    /// The stop has not finished: the file stays for the launch pass.
    public func release() {
        guard descriptor >= 0 else { return }
        if locked { flock(descriptor, LOCK_UN) }
        close(descriptor)
        descriptor = -1
        locked = false
    }

    deinit { release() }

    private static func contents(of fd: Int32) -> Data {
        var buffer = [UInt8](repeating: 0, count: 1_024)
        let count = pread(fd, &buffer, buffer.count, 0)
        return count > 0 ? Data(buffer[0..<count]) : Data()
    }

    private static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}
