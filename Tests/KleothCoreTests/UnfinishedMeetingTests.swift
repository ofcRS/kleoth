import Foundation
import Testing
@testable import KleothCore

/// What the launch pass does with a meeting folder whose stop never finished
/// (`UnfinishedMeeting`, docs/plans/2026-12-07-unfinished-meetings.md).
@Suite struct UnfinishedMeetingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func lane(
        _ name: String, inFlightBytes: Int64? = nil, modifiedAgo: TimeInterval = 3_600, finalReadable: Bool = false
    ) -> UnfinishedMeeting.Lane {
        UnfinishedMeeting.Lane(
            fileName: name,
            inFlightBytes: inFlightBytes,
            inFlightModified: inFlightBytes == nil ? nil : now.addingTimeInterval(-modifiedAgo),
            finalReadable: finalReadable
        )
    }

    private func snapshot(
        markerExisted: Bool = true,
        lock: UnfinishedMeeting.LockState = .acquired,
        lanes: [UnfinishedMeeting.Lane],
        hasMetadata: Bool = false,
        combinedReadable: Bool = false
    ) -> UnfinishedMeeting.Snapshot {
        UnfinishedMeeting.Snapshot(
            folderName: "meeting-2026-12-07-101500",
            markerExisted: markerExisted,
            lock: lock,
            lanes: lanes,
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
            snapshot(markerExisted: false, lanes: [lane("mic.m4a", finalReadable: true), lane("system.m4a", finalReadable: true)],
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
        // No marker (it could not be made) or a volume without locks: only the
        // lanes' age tells a live capture from a dead one.
        for (existed, lock) in [(false, UnfinishedMeeting.LockState.acquired), (true, .unavailable), (false, .unavailable)] {
            let fresh = UnfinishedMeeting.assess(
                snapshot(markerExisted: existed, lock: lock,
                         lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 3_600),
                                 lane("system.m4a", inFlightBytes: 9_000, modifiedAgo: 5)]),
                now: now
            )
            #expect(fresh == .beingRecorded)
            let stale = UnfinishedMeeting.assess(
                snapshot(markerExisted: existed, lock: lock,
                         lanes: [lane("mic.m4a", inFlightBytes: 9_000, modifiedAgo: 3_600),
                                 lane("system.m4a", inFlightBytes: 9_000,
                                      modifiedAgo: UnfinishedMeeting.liveWriteWindow + 1)]),
                now: now
            )
            #expect(stale != .beingRecorded)
        }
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
            snapshot(lanes: [lane("mic.m4a", inFlightBytes: 12_000, finalReadable: true),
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

    @Test func theMarkerIsHeldWhileRecordingAndKeptOrRemovedAtTheEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-marker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let markerURL = dir.appendingPathComponent(UnfinishedMeeting.markerFileName)

        let marker = try #require(UnfinishedMeetingMarker.begin(in: dir))
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        // The pass (another open file, as another process would be) finds it held.
        guard case .busy = AfterMeetingLock.tryLock(markerURL) else {
            Issue.record("a recording's marker must read as held")
            return
        }
        // A stop that did not finish lets go and leaves the file.
        marker.release()
        #expect(FileManager.default.fileExists(atPath: markerURL.path))
        guard case .acquired(let passLock) = AfterMeetingLock.tryLock(markerURL) else {
            Issue.record("a released marker must be free")
            return
        }
        passLock.release()

        // A stop that finished removes it.
        let next = try #require(UnfinishedMeetingMarker.begin(in: dir))
        next.finish()
        #expect(!FileManager.default.fileExists(atPath: markerURL.path))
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
