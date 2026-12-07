import Foundation
import Testing
@testable import KleothCore

/// What the launch pass does with a meeting folder whose stop never finished
/// (`UnfinishedMeeting`, docs/plans/2026-12-07-unfinished-meetings.md).
@Suite struct UnfinishedMeetingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func lane(
        _ name: String, inFlightBytes: Int64? = nil, modifiedAgo: TimeInterval = 3_600, finalReadable: Bool = false,
        finalSeconds: Double? = nil, inFlightSeconds: Double? = nil
    ) -> UnfinishedMeeting.Lane {
        UnfinishedMeeting.Lane(
            fileName: name,
            inFlightBytes: inFlightBytes,
            inFlightModified: inFlightBytes == nil ? nil : now.addingTimeInterval(-modifiedAgo),
            finalReadable: finalReadable, finalSeconds: finalSeconds, inFlightSeconds: inFlightSeconds
        )
    }

    private func snapshot(
        marker: UnfinishedMeeting.Marker? = nil,
        lock: UnfinishedMeeting.LockState = .acquired,
        lanes: [UnfinishedMeeting.Lane],
        otherFileNames: [String] = [],
        hasMetadata: Bool = false,
        combinedReadable: Bool = false
    ) -> UnfinishedMeeting.Snapshot {
        UnfinishedMeeting.Snapshot(
            folderName: "meeting-2026-12-07-101500",
            marker: marker ?? .present(owner: .thisMac, modified: now.addingTimeInterval(-7_200)),
            lock: lock,
            lanes: lanes,
            otherFileNames: otherFileNames,
            hasMetadata: hasMetadata,
            combinedReadable: combinedReadable
        )
    }

    // MARK: - Names

    @Test func inFlightNamesPairWithTheLaneFiles() {
        #expect(UnfinishedMeeting.inFlightFileName(forLane: "mic.m4a") == "mic.recording.aac")
        #expect(UnfinishedMeeting.inFlightFileName(forLane: "system.m4a") == "system.recording.aac")
        #expect(UnfinishedMeeting.laneFileName(forInFlight: "mic.recording.aac") == "mic.m4a")
        #expect(UnfinishedMeeting.laneFileName(forInFlight: "system.recording.aac") == "system.m4a")
        #expect(UnfinishedMeeting.laneFileName(forInFlight: "meeting.recording.aac") == nil)
        #expect(UnfinishedMeeting.laneFileName(forInFlight: "mic.m4a") == nil)
    }

    @Test func aFolderIsACandidateOnlyWithTheMarkerOrAnInFlightLane() {
        #expect(UnfinishedMeeting.isCandidate(fileNames: [".recording", "mic.m4a", "system.m4a"]))
        #expect(UnfinishedMeeting.isCandidate(fileNames: ["system.recording.aac"]))
        #expect(!UnfinishedMeeting.isCandidate(fileNames: ["mic.m4a", "system.m4a", "meeting.m4a", "meta.json"]))
        #expect(!UnfinishedMeeting.isCandidate(fileNames: []))
        // A screen recording's in-flight name is not a meeting lane.
        #expect(!UnfinishedMeeting.isCandidate(fileNames: ["screen-2026.recording.mp4"]))
    }

    // MARK: - Live or dead

    @Test func notUnfinishedWithoutTheMarkerOrAnInFlightLane() {
        let verdict = UnfinishedMeeting.assess(
            snapshot(marker: .absent, lanes: [lane("mic.m4a", finalReadable: true), lane("system.m4a", finalReadable: true)],
                     hasMetadata: true, combinedReadable: true),
            now: now
        )
        #expect(verdict == .notUnfinished)
    }

    @Test func aHeldMarkerIsALiveRecordingEvenWhenItsLanesAreOld() {
        let verdict = UnfinishedMeeting.assess(
            snapshot(lock: .busy, lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 7_200)]),
            now: now
        )
        #expect(verdict == .beingRecorded)
    }

    @Test func aMarkerWhoseLockIsFreeIsDeadEvenWhenItsLanesWereJustWritten() {
        // The relaunch right after a crash: the files are seconds old, but no
        // process holds the marker any more.
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 2),
                             lane("system.m4a", inFlightBytes: 9_000, modifiedAgo: 2)]),
            now: now
        )
        guard case .recover(let plan) = verdict else {
            Issue.record("expected a recovery, got \(verdict)")
            return
        }
        #expect(plan.finish == ["mic.m4a", "system.m4a"])
    }

    @Test func withoutAMarkerToTrustAFreshLaneMeansSomeoneMayStillBeWritingIt() {
        // No marker (it could not be made), one that names no Mac (empty,
        // unreadable), or this Mac's on a volume without locks: only the
        // lanes' age tells a live capture from a dead one.
        let old = now.addingTimeInterval(-7_200)
        let cases: [(UnfinishedMeeting.Marker, UnfinishedMeeting.LockState)] = [
            (.absent, .acquired), (.absent, .unavailable),
            (.present(owner: .unknown, modified: old), .acquired),
            (.present(owner: .unknown, modified: old), .unavailable),
            (.present(owner: .unknown, modified: nil), .acquired),
            (.present(owner: .thisMac, modified: old), .unavailable),
        ]
        for (marker, lock) in cases {
            let fresh = UnfinishedMeeting.assess(
                snapshot(marker: marker, lock: lock,
                         lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 3_600),
                                 lane("system.m4a", inFlightBytes: 9_000, modifiedAgo: 5)]),
                now: now
            )
            #expect(fresh == .beingRecorded, "\(marker) \(lock)")
            let stale = UnfinishedMeeting.assess(
                snapshot(marker: marker, lock: lock,
                         lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 3_600),
                                 lane("system.m4a", inFlightBytes: 9_000,
                                      modifiedAgo: UnfinishedMeeting.liveWriteWindow + 1)]),
                now: now
            )
            guard case .recover = stale else {
                Issue.record("stale lanes under \(marker) \(lock) must be recovered, got \(stale)")
                continue
            }
        }
    }

    @Test func anotherMacsMarkerIsNeverTouchedHoweverOld() {
        // A meetings folder synced between Macs: the other Mac's lock cannot
        // be seen from here, so its free-looking marker proves nothing.
        for (modifiedAgo, lock) in [(5.0, UnfinishedMeeting.LockState.acquired), (30 * 86_400, .acquired), (30 * 86_400, .unavailable)] {
            let verdict = UnfinishedMeeting.assess(
                snapshot(marker: .present(owner: .otherMac, modified: now.addingTimeInterval(-modifiedAgo)), lock: lock,
                         lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: modifiedAgo),
                                 lane("system.m4a", inFlightBytes: 9_000, modifiedAgo: modifiedAgo)]),
                now: now
            )
            #expect(verdict == .otherMac)
        }
        // Even with nothing in flight (its stop is between lanes and meta.json).
        let quiet = UnfinishedMeeting.assess(
            snapshot(marker: .present(owner: .otherMac, modified: nil),
                     lanes: [lane("mic.m4a", finalReadable: true), lane("system.m4a", finalReadable: true)]),
            now: now
        )
        #expect(quiet == .otherMac)
    }

    @Test func aFreshMarkerThatNamesNoMacWaitsEvenWithNoLaneYet() {
        // A crash right after the marker was made, or a recording on a Mac
        // whose marker this one cannot read: its age is all there is.
        let fresh = UnfinishedMeeting.assess(
            snapshot(marker: .present(owner: .unknown, modified: now.addingTimeInterval(-5)), lanes: []),
            now: now
        )
        #expect(fresh == .beingRecorded)
        let stale = UnfinishedMeeting.assess(
            snapshot(marker: .present(owner: .unknown, modified: now.addingTimeInterval(-600)), lanes: []),
            now: now
        )
        #expect(stale == .recover(UnfinishedMeeting.Plan(
            finish: [], discardInFlight: [], writeMetadata: false, rebuildCombined: false, removeFolder: true
        )))
    }

    // MARK: - The plan

    @Test func aKilledRecordingGetsItsLanesItsMetadataAndItsCombinedFile() {
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 12_000), lane("system.m4a", inFlightBytes: 40_000)]),
            now: now
        )
        #expect(verdict == .recover(UnfinishedMeeting.Plan(
            finish: ["mic.m4a", "system.m4a"], discardInFlight: [], writeMetadata: true, rebuildCombined: true
        )))
    }

    @Test func aLaneAlreadyFinishedOnlyLosesItsInFlightCopy() {
        // Killed between the rename of `mic.m4a` and the removal of its
        // in-flight file: the finished lane is kept as it is.
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 12_000, finalReadable: true, finalSeconds: 3.0, inFlightSeconds: 3.0),
                             lane("system.m4a", inFlightBytes: 40_000)]),
            now: now
        )
        #expect(verdict == .recover(UnfinishedMeeting.Plan(
            finish: ["system.m4a"], discardInFlight: ["mic.m4a"], writeMetadata: true, rebuildCombined: true
        )))
    }

    @Test func anEmptyInFlightLaneIsRemovedNotFinished() {
        // A lane that never got a frame (a microphone whose every write failed).
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 0), lane("system.m4a", inFlightBytes: 40_000)]),
            now: now
        )
        #expect(verdict == .recover(UnfinishedMeeting.Plan(
            finish: ["system.m4a"], discardInFlight: ["mic.m4a"], writeMetadata: true, rebuildCombined: true
        )))
    }

    @Test func aQuitThatFinishedTheLanesAndMetadataLeavesOnlyTheCombine() {
        // A quit whose combine did not finish in its budget: lanes and
        // meta.json are there, the marker still is.
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", finalReadable: true), lane("system.m4a", finalReadable: true)],
                     hasMetadata: true),
            now: now
        )
        #expect(verdict == .recover(UnfinishedMeeting.Plan(
            finish: [], discardInFlight: [], writeMetadata: false, rebuildCombined: true
        )))
    }

    @Test func aLaneFinishedHereRebuildsTheCombinedFileTheStopMade() {
        // The stop could not finish the microphone's lane and combined the
        // other side alone: once the pass finishes it, `meeting.m4a` is made again.
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 12_000), lane("system.m4a", finalReadable: true)],
                     hasMetadata: true, combinedReadable: true),
            now: now
        )
        #expect(verdict == .recover(UnfinishedMeeting.Plan(
            finish: ["mic.m4a"], discardInFlight: [], writeMetadata: false, rebuildCombined: true
        )))
    }

    @Test func aFolderWithNothingButTheMarkerAndEmptyLanesGoesWithNoHistoryRow() {
        // A recording stopped in its first instant (or a start that died).
        let emptyLanes = [lane("mic.m4a", inFlightBytes: 0), lane("system.m4a", inFlightBytes: 0)]
        for lanes in [emptyLanes, [lane("mic.m4a"), lane("system.m4a")], [lane("mic.m4a", inFlightBytes: 0), lane("system.m4a")]] {
            let verdict = UnfinishedMeeting.assess(snapshot(lanes: lanes), now: now)
            guard case .recover(let plan) = verdict else {
                Issue.record("expected a recovery, got \(verdict)")
                continue
            }
            #expect(plan.removeFolder)
            #expect(!plan.writeMetadata && !plan.rebuildCombined && plan.finish.isEmpty)
        }
        // Anything else in it (a meta.json, a file of the user's): kept, and
        // still no meta.json written for a meeting with no audio.
        for (other, meta) in [(["notes.txt"], false), ([], true), (["meeting.m4a"], false)] {
            let verdict = UnfinishedMeeting.assess(
                snapshot(lanes: emptyLanes, otherFileNames: other, hasMetadata: meta), now: now
            )
            #expect(verdict == .recover(UnfinishedMeeting.Plan(
                finish: [], discardInFlight: ["mic.m4a", "system.m4a"], writeMetadata: false, rebuildCombined: false,
                removeFolder: false
            )))
        }
    }

    @Test func aQuitThatFinishedEverythingOnlyClearsTheMarker() {
        let verdict = UnfinishedMeeting.assess(
            snapshot(lanes: [lane("mic.m4a", finalReadable: true), lane("system.m4a", finalReadable: true)],
                     hasMetadata: true, combinedReadable: true),
            now: now
        )
        let plan = UnfinishedMeeting.Plan(finish: [], discardInFlight: [], writeMetadata: false, rebuildCombined: false)
        #expect(verdict == .recover(plan))
        #expect(plan.isEmpty)
    }

    // MARK: - The marker

    private func scratchFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-marker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private let here = "aaaaaaaaaaaaaaaa"
    private let elsewhere = "bbbbbbbbbbbbbbbb"

    @Test func theMarkerIsHeldWhileRecordingAndKeptOrRemovedAtTheEnd() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)

        let marker = try #require(UnfinishedMeetingMarker.begin(in: dir, host: here))
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        // The pass (another open file, as another process would be) finds it held.
        let held = UnfinishedMeetingMarker.look(in: dir, thisHost: here)
        #expect(held.lock == .busy)
        if case .present(.thisMac, _) = held.marker {} else { Issue.record("a recording's marker names this Mac") }
        // A stop that did not finish lets go and leaves the file.
        marker.release()
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        let free = UnfinishedMeetingMarker.look(in: dir, thisHost: here)
        #expect(free.lock == .acquired)
        #expect(!free.madeByPass)
        guard case .present(.thisMac, _) = free.marker else {
            Issue.record("this Mac's marker must read as this Mac's, got \(free.marker)")
            return
        }
        free.handle?.release()

        // A stop that finished removes it.
        try FileManager.default.removeItem(at: markerURL)
        let next = try #require(UnfinishedMeetingMarker.begin(in: dir, host: here))
        next.finish()
        #expect(!FileManager.default.fileExists(atPath: markerURL.path))
    }

    @Test func aMarkerThatCannotBeLockedIsNotLeftBehind() throws {
        // A volume without `flock`: the recording goes on with no marker, and
        // no empty `.recording` stays to bring the folder back every launch.
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = UnfinishedMeetingMarker.begin(in: dir, host: here, lock: { _ in errno = ENOTSUP; return -1 })
        #expect(marker == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func theMarkerNamesTheMacThatRecords() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = try #require(UnfinishedMeetingMarker.begin(in: dir, host: elsewhere))
        marker.release()
        // Seen from this Mac, the other Mac's marker is the other Mac's, even
        // with its lock free (a synced folder).
        let look = UnfinishedMeetingMarker.look(in: dir, thisHost: here)
        guard case .present(.otherMac, _) = look.marker else {
            Issue.record("expected the other Mac's marker, got \(look.marker)")
            return
        }
        look.handle?.release()
        // An empty marker (or one that names no Mac) is unknown.
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)
        try Data().write(to: markerURL)
        let empty = UnfinishedMeetingMarker.look(in: dir, thisHost: here)
        guard case .present(.unknown, _) = empty.marker else {
            Issue.record("expected an unknown marker, got \(empty.marker)")
            return
        }
    }

    @Test func aStopThatFinishesWhileThePassLooksIsNotCountedAsAMarker() throws {
        // The pass listed the folder with its marker; the stop then finished
        // (removed it and let go) before the pass's lock. The marker found
        // under the lock is none, and the pass's own is made and named so.
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)
        let stop = try #require(UnfinishedMeetingMarker.begin(in: dir, host: here))
        var finished = false
        let look = UnfinishedMeetingMarker.look(in: dir, thisHost: here, beforeLock: {
            guard !finished else { return }
            finished = true
            stop.finish()
        })
        #expect(look.marker == .absent)
        #expect(look.madeByPass)
        #expect(look.lock == .acquired)
        // The pass's own marker names no Mac, and goes with the pass.
        let data = try Data(contentsOf: markerURL)
        #expect(UnfinishedMeeting.owner(ofMarker: data, thisHost: here) == .unknown)
        #expect(look.handle?.remove() == true)
        #expect(!FileManager.default.fileExists(atPath: markerURL.path))
    }

    @Test func aMarkerIsRemovedOnlyWhileItsNameStillPointsAtIt() throws {
        let dir = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)
        let first = try #require(UnfinishedMeetingMarker.begin(in: dir, host: here))
        // Replaced under it (removed by hand, then a new recording's marker).
        try FileManager.default.removeItem(at: markerURL)
        let second = try #require(UnfinishedMeetingMarker.begin(in: dir, host: here))
        first.finish()
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        second.finish()
        #expect(!FileManager.default.fileExists(atPath: markerURL.path))
    }

    @Test func theHostIDIsAStableHashThatHidesTheUUID() {
        let uuid = "12345678-90AB-CDEF-1234-567890ABCDEF"
        let id = UnfinishedMeeting.hostID(hardwareUUID: uuid)
        #expect(id.count == 16)
        #expect(id.allSatisfy { $0.isHexDigit })
        #expect(id == UnfinishedMeeting.hostID(hardwareUUID: uuid.lowercased()))
        #expect(id != UnfinishedMeeting.hostID(hardwareUUID: "12345678-90AB-CDEF-1234-567890ABCDEE"))
        #expect(!id.uppercased().contains("12345678"))
        // This Mac has one, and it is the same every time.
        #expect(UnfinishedMeeting.currentHostID?.count == 16)
        #expect(UnfinishedMeeting.markerData(host: id).count > 0)
        #expect(UnfinishedMeeting.owner(ofMarker: UnfinishedMeeting.markerData(host: id), thisHost: id) == .thisMac)
        #expect(UnfinishedMeeting.owner(ofMarker: UnfinishedMeeting.markerData(host: id), thisHost: here) == .otherMac)
        #expect(UnfinishedMeeting.owner(ofMarker: UnfinishedMeeting.markerData(host: nil), thisHost: here) == .unknown)
        #expect(UnfinishedMeeting.owner(ofMarker: Data("garbage".utf8), thisHost: here) == .unknown)
        #expect(UnfinishedMeeting.owner(ofMarker: UnfinishedMeeting.markerData(host: id), thisHost: nil) == .unknown)
    }

    // MARK: - The hand-off

    private func handOff(
        marker: Bool = false, meta: Bool = false, finished: Bool = false, leftUnfinished: Bool = false,
        auto: Bool = true, before: Set<UnfinishedMeeting.HandOff> = [], transcript: Bool = false
    ) -> UnfinishedMeeting.HandOff {
        UnfinishedMeeting.handOff(
            markerFound: marker, wroteMetadata: meta, finishedLanes: finished, lanesLeftUnfinished: leftUnfinished,
            autoTranscribe: auto, alreadyHandedOff: { before.contains($0) }, hasTranscript: transcript
        )
    }

    @Test func aRecoveredMeetingIsHandedToTranscriptionAtMostOnce() {
        // What a stop never got to, with auto-transcribe on: queued.
        #expect(handOff(marker: true) == .transcribe)
        #expect(handOff(meta: true) == .transcribe)
        #expect(handOff(finished: true) == .transcribe)
        // Never twice, whatever the folder still looks like.
        #expect(handOff(marker: true, meta: true, finished: true, before: [.transcribe, .transcribeAgain]) == .none)
        // Auto-transcribe off: it lists as Untranscribed.
        #expect(handOff(marker: true, meta: true, finished: true, auto: false) == .none)
        // A transcript made before a lane was finished here: again, once.
        #expect(handOff(finished: true, transcript: true) == .transcribeAgain)
        #expect(handOff(finished: true, before: [.transcribeAgain], transcript: true) == .none)
        // A transcript and nothing finished here: left alone.
        #expect(handOff(marker: true, transcript: true) == .none)
        // Nothing done here (a lane already finished, a stray in-flight copy).
        #expect(handOff() == .none)
    }

    @Test func aMeetingWithALaneLeftUnfinishedIsNotTranscribedFromTheOtherAlone() {
        // 0.7.1: the system lane could not be finished, the pass handed the
        // meeting on anyway, and it was transcribed from the microphone alone.
        #expect(handOff(marker: true, leftUnfinished: true) == .none)
        #expect(handOff(marker: true, finished: true, leftUnfinished: true) == .none)
        #expect(handOff(finished: true, leftUnfinished: true, transcript: true) == .none)
        // A later launch finishes it: the meeting is handed on then, and a
        // transcript 0.7.1 made from one lane is made again — its record is
        // the first kind's, not this one's.
        #expect(handOff(finished: true, before: [.transcribe], transcript: true) == .transcribeAgain)
        #expect(UnfinishedMeeting.handOffRecord(path: "/m/meeting-1", kind: .transcribe) == "/m/meeting-1")
        #expect(UnfinishedMeeting.handOffRecord(path: "/m/meeting-1", kind: .transcribeAgain) == "/m/meeting-1#again")
    }

    @Test func aHandOffWhoseTranscriptNeverCameGetsOneMoreOnceALaneIsFinished() {
        // 0.7.1 handed the meeting on (recorded) and no transcript came of it
        // (a failure, a quit): a lane finished here now gives it one more,
        // under the second record.
        #expect(handOff(finished: true, before: [.transcribe]) == .transcribeAgain)
        #expect(handOff(finished: true, before: [.transcribe, .transcribeAgain]) == .none)
        // Nothing finished here: still never twice (a hand-off that crashes
        // never loops).
        #expect(handOff(marker: true, meta: true, before: [.transcribe]) == .none)
    }

    @Test func aHandOffRecordKeepsAPathThatHoldsAHash() {
        typealias U = UnfinishedMeeting
        #expect(U.handOffRecordPath("/Users/a/Kleoth #2/meeting-1") == "/Users/a/Kleoth #2/meeting-1")
        #expect(U.handOffRecordPath("/Users/a/Kleoth #2/meeting-1#again") == "/Users/a/Kleoth #2/meeting-1")
        #expect(U.handOffRecordPath(U.handOffRecord(path: "/m/a#b", kind: .transcribeAgain)) == "/m/a#b")
        #expect(U.handOffRecordPath("/m/meeting-1") == "/m/meeting-1")
    }

    @Test func aFinishedFileBesideTheInFlightLaneIsKeptWhenItHoldsAllOfIt() {
        // Both `mic.m4a` and `mic.recording.aac`: a finish cut between its
        // rename and its removal of the in-flight file (the same frames), or
        // an `.m4a` someone made from a copy. The longer one is the lane.
        func plan(final: Double?, inFlight: Double?, readable: Bool = true) -> UnfinishedMeeting.Plan? {
            let lane = UnfinishedMeeting.Lane(
                fileName: "mic.m4a", inFlightBytes: 40_000, inFlightModified: Date().addingTimeInterval(-7_200),
                finalBytes: readable ? 39_000 : 600, finalReadable: readable, finalSeconds: final, inFlightSeconds: inFlight
            )
            guard case .recover(let plan) = UnfinishedMeeting.assess(snapshot(lanes: [lane], hasMetadata: true), now: Date())
            else { return nil }
            return plan
        }
        // The same audio (the cut lane's finish drops its last frame, 64 ms
        // at 16 kHz): the `.m4a` stays, the copy goes.
        let same = plan(final: 62.5 - 0.064, inFlight: 62.5)
        #expect(same?.discardInFlight == ["mic.m4a"])
        #expect(same?.finish == [])
        #expect(same?.keepInFlightAside == [])
        // Not measured (either one): neither is deleted; the `.m4a` stays the lane.
        for (final, inFlight) in [(nil, nil), (30.0, nil), (nil, 30.0)] as [(Double?, Double?)] {
            let unmeasured = plan(final: final, inFlight: inFlight)
            #expect(unmeasured?.keepInFlightAside == ["mic.m4a"])
            #expect(unmeasured?.discardInFlight == [])
            #expect(unmeasured?.finish == [])
        }
        // A shorter `.m4a`: the in-flight file is finished, the `.m4a` kept aside.
        let shorter = plan(final: 25, inFlight: 62.5)
        #expect(shorter?.finish == ["mic.m4a"])
        #expect(shorter?.setAsideFinal == ["mic.m4a"])
        #expect(shorter?.discardInFlight == [])
        // An `.m4a` that does not read: finished over it, nothing to keep.
        let broken = plan(final: nil, inFlight: 62.5, readable: false)
        #expect(broken?.finish == ["mic.m4a"])
        #expect(broken?.setAsideFinal == [])
        #expect(UnfinishedMeeting.keptFileName(forLane: "mic.m4a", taken: []) == "mic.recording.kept.aac")
        #expect(!UnfinishedMeeting.isCandidate(fileNames: ["mic.recording.kept.aac"]))
        #expect(UnfinishedMeeting.setAsideFileName(forLane: "mic.m4a", taken: []) == "mic.before-recovery.m4a")
        #expect(UnfinishedMeeting.setAsideFileName(forLane: "mic.m4a", taken: ["mic.before-recovery.m4a"]) == "mic.before-recovery-2.m4a")
    }

    @Test func aDamagedLaneIsKeptUnderANameThePassNeverRevisits() {
        let name = UnfinishedMeeting.damagedFileName(forLane: "mic.m4a", taken: [])
        #expect(name == "mic.recording.damaged.aac")
        #expect(!UnfinishedMeeting.isCandidate(fileNames: [name]))
        #expect(UnfinishedMeeting.damagedFileName(forLane: "mic.m4a", taken: [name]) == "mic.recording.damaged-2.aac")
        #expect(UnfinishedMeeting.damagedFileName(
            forLane: "system.m4a", taken: ["system.recording.damaged.aac", "system.recording.damaged-2.aac"]
        ) == "system.recording.damaged-3.aac")
    }

    // MARK: - Interrupted before 0.7.1

    private func box(_ type: String, payload: Int) -> [UInt8] {
        let size = UInt32(8 + payload)
        return [UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            + Array(type.utf8) + [UInt8](repeating: 0x5A, count: payload)
    }

    private func indexState(_ bytes: [UInt8]) -> MPEG4Index.State {
        let data = Data(bytes)
        return MPEG4Index.state(size: UInt64(data.count)) { offset, count in
            guard offset < UInt64(data.count) else { return nil }
            let start = Int(offset)
            return data.subdata(in: start..<min(data.count, start + count))
        }
    }

    @Test func anM4ACutBeforeItsIndexIsToldFromAWholeOne() {
        // How AVAudioFile writes it: ftyp, the audio, the index at close.
        #expect(indexState(box("ftyp", payload: 20) + box("mdat", payload: 4_000) + box("moov", payload: 300)) == .complete)
        #expect(indexState(box("ftyp", payload: 20) + box("moov", payload: 300) + box("mdat", payload: 4_000)) == .complete)
        // Cut before the close: the audio and no index.
        #expect(indexState(box("ftyp", payload: 20) + box("mdat", payload: 4_000)) == .missing)
        // ... the audio box's size never written (0 = to the end of the file).
        #expect(indexState(box("ftyp", payload: 20) + [0, 0, 0, 0] + Array("mdat".utf8) + [UInt8](repeating: 1, count: 900)) == .missing)
        // ... the file shorter than the audio box says.
        #expect(indexState(box("ftyp", payload: 20) + Array(box("mdat", payload: 4_000).prefix(1_000))) == .missing)
        #expect(indexState(box("ftyp", payload: 20)) == .missing)
        // Not an MPEG-4 file at all.
        #expect(indexState([0xFF, 0xF1, 0x50, 0x80, 0x10, 0x1F, 0xFC] + [UInt8](repeating: 0, count: 100)) == .notMPEG4)
        #expect(indexState([]) == .notMPEG4)
        #expect(MPEG4Index.state(of: URL(fileURLWithPath: "/nonexistent/kleoth/mic.m4a")) == .notMPEG4)
    }

    // MARK: - Minimal metadata

    @Test func minimalMetadataComesFromTheFolderName() throws {
        let metadata = try #require(UnfinishedMeeting.minimalMetadata(folderName: "meeting-2026-12-07-101500"))
        let started = try #require(MeetingLibrary.folderDate("meeting-2026-12-07-101500"))
        #expect(metadata.title == MeetingNaming.placeholderTitle(service: nil, startedAt: started))
        #expect(metadata.date == "2026-12-07")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        #expect(metadata.startedAt == iso.string(from: started))
        #expect(metadata.participants.isEmpty)
        // A recording only starts once the notice is acknowledged.
        #expect(metadata.consentAcknowledged)
        #expect(metadata.context == nil)
        #expect(metadata.transcriptTier == nil && metadata.model == nil && metadata.cost == nil)
        // A second folder in the same second keeps its own start.
        #expect(UnfinishedMeeting.minimalMetadata(folderName: "meeting-2026-12-07-101500-2")?.date == "2026-12-07")
        #expect(UnfinishedMeeting.minimalMetadata(folderName: "not-a-meeting") == nil)
    }
}
