import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingScanTests {
    let t0 = AfterMeetingFixture.start
    let utc = TimeZone(identifier: "UTC")!

    @Test func theLinkNamesOnePlainFolder() throws {
        #expect(AfterMeetingLink.url(forMeetingId: "meeting-2026-01-01-100000") == "kleoth://meeting/meeting-2026-01-01-100000")
        #expect(AfterMeetingLink.url(forMeetingId: "a b") == "kleoth://meeting/a%20b")
        func id(_ text: String) -> String? { URL(string: text).flatMap(AfterMeetingLink.meetingId(from:)) }
        #expect(id("kleoth://meeting/meeting-2026-01-01-100000") == "meeting-2026-01-01-100000")
        #expect(id("kleoth://meeting/a%20b") == "a b")
        #expect(id("kleoth://meeting/..") == nil)
        #expect(id("kleoth://meeting/.hidden") == nil)
        #expect(id("kleoth://meeting/a/b") == nil)
        #expect(id("kleoth://meeting/a%2Fb") == nil)
        #expect(id("kleoth://meeting/") == nil)
        #expect(id("kleoth://start") == nil)
        #expect(id("https://meeting/x") == nil)
    }

    @Test func aMeetingLoadsWithItsSummaryAndPeople() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let meeting = try AfterMeetingMeeting.load(from: dir)
        #expect(meeting.id == "meeting-2026-01-01-100000")
        #expect(meeting.title == "Invented planning")
        #expect(meeting.date == "2026-01-01")
        #expect(meeting.startedAtText == "2026-01-01T10:00:00Z")
        #expect(meeting.participants == ["Alex Example"])
        #expect(meeting.summary.actionItems.count == 2)
        #expect(meeting.speakerNames["speaker_0"] == "Sam Invented")
        #expect(meeting.transcript?.utterances.isEmpty == false)
        #expect(meeting.transcriptTier == TranscriptTier.sotaScribe)
        #expect(throws: AfterMeetingMeeting.LoadError.missing) {
            try AfterMeetingMeeting.load(from: library.root.appendingPathComponent("meeting-1999-01-01-000000"))
        }
    }

    @Test func theSampleIsAMeetingThatLoads() throws {
        let parent = try AfterMeetingFixture.temporaryFolder("sample")
        defer { try? FileManager.default.removeItem(at: parent) }
        let dir = try AfterMeetingSample.write(in: parent)
        let meeting = try AfterMeetingMeeting.load(from: dir)
        #expect(meeting.title == AfterMeetingSample.title)
        #expect(meeting.summary.actionItems.count == 2)
        for file in ["summary.md", "summary.json", "transcript.md", "transcript.json", "meta.json", "speakers.json"] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path), "\(file)")
        }
    }

    @Test func scanFindsRecordsAndEachActionsLatest() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let a = try AfterMeetingFixture.folder(in: library, name: "meeting-2026-01-01-100000")
        let b = try AfterMeetingFixture.folder(in: library, name: "meeting-2026-01-02-100000")
        try AfterMeetingFixture.folder(in: library, name: "meeting-2026-01-03-100000")    // never acted on
        let store = AfterMeetingStore()
        try store.save(AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0,
                                         finishedAt: t0.addingTimeInterval(5), detail: "HTTP 200"), for: .webhook, in: a)
        try store.save(AfterMeetingEntry(state: .failed, trigger: .automatic, attempts: 6, queuedAt: t0.addingTimeInterval(86_400),
                                         finishedAt: t0.addingTimeInterval(90_000), lastError: "HTTP 503 (gave up after 6 attempts)"),
                       for: .webhook, in: b)
        try store.save(AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0), for: .notes, in: a)

        let items = AfterMeetingScan.scan(root: library.root)
        #expect(items.map(\.directory.lastPathComponent) == ["meeting-2026-01-01-100000", "meeting-2026-01-02-100000"])
        let latest = AfterMeetingScan.lastResults(items)
        #expect(latest[.webhook]?.directory.lastPathComponent == "meeting-2026-01-02-100000")
        #expect(latest[.notes]?.directory.lastPathComponent == "meeting-2026-01-01-100000")
        #expect(latest[.command] == nil)
    }

    @Test func describeSaysWhatHappenedAndWhatIsNext() {
        let now = t0.addingTimeInterval(120)
        let done = AfterMeetingEntry(state: .done, trigger: .automatic, attempts: 1, queuedAt: t0, finishedAt: t0, detail: "HTTP 204")
        #expect(AfterMeetingScan.describe(done, now: now, timeZone: utc) == "Done · 10:00 — HTTP 204")
        let failed = AfterMeetingEntry(state: .failed, trigger: .automatic, attempts: 1, queuedAt: t0, finishedAt: t0, lastError: "Exit 1: nope")
        #expect(AfterMeetingScan.describe(failed, now: now, timeZone: utc) == "Failed · 10:00 — Exit 1: nope")
        let waiting = AfterMeetingEntry(trigger: .automatic, attempts: 2, queuedAt: t0, lastAttemptAt: t0,
                                        nextAttemptAt: t0.addingTimeInterval(300), lastError: "Exit 75: later")
        #expect(AfterMeetingScan.describe(waiting, now: now, timeZone: utc) == "Trying again at 10:05 (attempt 3 of 6) — Exit 75: later")
        #expect(AfterMeetingScan.describe(AfterMeetingEntry(trigger: .byHand, queuedAt: t0), now: now, timeZone: utc) == "Waiting to run")
        let yesterday = AfterMeetingScan.describe(done, now: t0.addingTimeInterval(2 * 86_400), timeZone: utc)
        #expect(yesterday == "Done · 1 Jan 10:00 — HTTP 204")
    }

    /// Settings names the meeting as History does, never by its folder.
    @Test func aMeetingIsNamedByItsTitleElseItsDate() {
        let folder = "meeting-2026-01-05-100000"
        #expect(AfterMeetingScan.meetingName(title: "Lighthouse relaunch", folder: folder) == "Lighthouse relaunch")
        for unread in [nil, "", "  ", folder] {    // History shows the folder's name for a `meta.json` it can't read
            #expect(AfterMeetingScan.meetingName(title: unread, folder: folder) == "5 Jan 2026, 10:00")
        }
        #expect(AfterMeetingScan.meetingName(title: nil, folder: "invented") == "invented")
    }
}
