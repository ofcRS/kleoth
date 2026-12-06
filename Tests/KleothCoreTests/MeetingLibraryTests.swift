import Testing
import Foundation
@testable import KleothCore

/// The meetings folder read for `kleoth list/show` and the MCP tools:
/// tolerant of old and half-written folders, addressed by folder name,
/// prefix or path. Invented meetings only.
@Suite struct MeetingLibraryTests {
    @Test func listsMeetingsNewestFirstAndSkipsWhatIsNotAMeeting() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting("meeting-2026-03-02-100000", title: "Older", startedAt: "2026-03-02T10:00:00Z",
                            turns: [.init(speaker: "speaker_0", start: 0, text: "hello there")])
        try fixture.meeting("meeting-2026-03-04-090000", title: "Newer", startedAt: "2026-03-04T09:00:00Z")
        // Not meetings: the app's own folders, an empty folder, a header-only recording, a stray file.
        for reserved in ["dictations", "screen-recordings", "context"] {
            try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent(reserved), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("meeting-2026-03-05-080000"), withIntermediateDirectories: true)
        try fixture.meeting("meeting-2026-03-06-080000", title: nil, audio: 28)
        try Data("x".utf8).write(to: fixture.root.appendingPathComponent("notes.txt"))

        let listings = fixture.library.listings()
        #expect(listings.map(\.id) == ["meeting-2026-03-04-090000", "meeting-2026-03-02-100000"])
        let older = try #require(listings.last)
        #expect(older.title == "Older")
        #expect(older.hasTranscript && older.transcriptLabel == "cloud")
        #expect(!older.hasSummary)
        #expect(older.durationSeconds == 1_800)
        #expect(listings.first?.transcriptLabel == nil) // no transcript.json: no tier shown
    }

    @Test func readsAnOldFolderWithoutMetaJSON() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        // Before 0.5.1: audio only, the folder name the only date.
        try fixture.meeting("meeting-2025-09-01-143000", title: nil, audio: 4_096)
        // An older `recording-` folder with a transcript.
        try fixture.meeting("recording-2025-08-01", title: nil,
                            turns: [.init(speaker: "speaker_0", start: 0, text: "old words")])

        let listings = fixture.library.listings()
        #expect(listings.count == 2)
        let old = try #require(listings.first { $0.id == "meeting-2025-09-01-143000" })
        #expect(!old.hasMetadata)
        #expect(old.hasAudio)
        #expect(old.title.hasPrefix("Recording · "))
        #expect(old.date == "2025-09-01")
        #expect(old.startedAt != nil)
        let recording = try #require(listings.first { $0.id == "recording-2025-08-01" })
        #expect(recording.title == "Recording · recording-2025-08-01")
        #expect(recording.hasTranscript)
    }

    @Test func toleratesABrokenOrForeignMetaJSON() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let half = try fixture.meeting("meeting-2026-02-01-100000", title: nil, audio: 4_096)
        try Data("{\"title\": \"Cut off".utf8).write(to: half.appendingPathComponent("meta.json"))
        // Fields of the wrong type and keys this reader does not know.
        let odd = try fixture.meeting("meeting-2026-02-02-100000", title: nil)
        try fixture.write([
            "title": "Odd one", "participants": "not a list", "started_at": 12,
            "calendar": ["attendees": [["email": "someone@example.com"]]], "series_key": "abc",
        ], to: odd.appendingPathComponent("meta.json"))

        let listings = fixture.library.listings()
        #expect(listings.count == 2)
        let broken = try #require(listings.first { $0.id == "meeting-2026-02-01-100000" })
        #expect(broken.title.hasPrefix("Recording · "))
        let oddListing = try #require(listings.first { $0.id == "meeting-2026-02-02-100000" })
        #expect(oddListing.title == "Odd one")
        #expect(oddListing.participants.isEmpty)
        #expect(oddListing.startedAt == nil)
    }

    @Test func peopleJoinParticipantsAndNamedSpeakers() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting("meeting-2026-03-01-100000", participants: ["Alice Example"],
                            turns: [.init(speaker: "speaker_0", start: 0, text: "hi")],
                            speakers: ["speaker_0": "You", "speaker_1": "Alice Example", "speaker_2": "speaker_2", "speaker_3": "Bob Sample"])
        let listing = try #require(fixture.library.listings().first)
        #expect(listing.speakers == ["You", "Alice Example", "Bob Sample"])
        #expect(listing.people == ["Alice Example", "You", "Bob Sample"])
    }

    @Test func resolvesByNamePrefixAndPath() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting("meeting-2026-03-02-100000", startedAt: "2026-03-02T10:00:00Z")
        try fixture.meeting("meeting-2026-03-02-150000", startedAt: "2026-03-02T15:00:00Z")
        try fixture.meeting("meeting-2026-03-04-090000", startedAt: "2026-03-04T09:00:00Z")
        let library = fixture.library

        #expect(try library.resolve("meeting-2026-03-02-100000").id == "meeting-2026-03-02-100000")
        #expect(try library.resolve("2026-03-04").id == "meeting-2026-03-04-090000")
        #expect(try library.resolve("MEETING-2026-03-02-15").id == "meeting-2026-03-02-150000")
        let path = fixture.root.appendingPathComponent("meeting-2026-03-04-090000").path
        #expect(try library.resolve(path).id == "meeting-2026-03-04-090000")

        #expect(throws: MeetingLibraryError.self) { try library.resolve("2026-03-02") }
        do {
            _ = try library.resolve("2026-03-02")
        } catch let MeetingLibraryError.ambiguous(_, candidates, total) {
            #expect(total == 2)
            #expect(Set(candidates) == ["meeting-2026-03-02-100000", "meeting-2026-03-02-150000"])
        }
        #expect(throws: MeetingLibraryError.self) { try library.resolve("2027") }
        #expect(throws: MeetingLibraryError.self) { try library.resolve("  ") }
        // Outside the library: only the CLI may, and only a meeting folder.
        #expect(throws: MeetingLibraryError.self) { try library.resolve("/etc") }
        #expect(throws: MeetingLibraryError.self) { try library.resolve(fixture.root.path + "/../cache") }
        let outside = try LibraryFixture()
        defer { outside.remove() }
        let elsewhere = try outside.meeting("meeting-2026-01-01-100000")
        #expect(throws: MeetingLibraryError.self) { try library.resolve(elsewhere.path) }
        #expect(try library.resolve(elsewhere.path, allowOutside: true).id == "meeting-2026-01-01-100000")
    }

    @Test func filtersByDayParticipantAndTitle() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting("meeting-2026-03-02-100000", title: "Budget review", startedAt: "2026-03-02T12:00:00Z", participants: ["Zoë Placeholder"])
        try fixture.meeting("meeting-2026-03-04-090000", title: "Планёрка", startedAt: "2026-03-04T12:00:00Z", participants: ["Борис Тестов"])
        let listings = fixture.library.listings()
        func ids(_ filter: MeetingFilter) -> [String] { listings.filter(filter.matches).map(\.id) }

        let since = try #require(MeetingFilter.parseBound("2026-03-03", endOfDay: false))
        #expect(ids(MeetingFilter(since: since)) == ["meeting-2026-03-04-090000"])
        let until = try #require(MeetingFilter.parseBound("2026-03-02", endOfDay: true))
        #expect(ids(MeetingFilter(until: until)) == ["meeting-2026-03-02-100000"])
        // Case and accents ignored, ё read as е.
        #expect(ids(MeetingFilter(participant: "zoe")) == ["meeting-2026-03-02-100000"])
        #expect(ids(MeetingFilter(participant: "борис")) == ["meeting-2026-03-04-090000"])
        #expect(ids(MeetingFilter(titleText: "планерка")) == ["meeting-2026-03-04-090000"])
        #expect(MeetingFilter.parseBound("yesterday", endOfDay: false) == nil)
        #expect(MeetingFilter.parseBound("2026-03-02T10:00:00+03:00", endOfDay: false) != nil)
    }

    @Test func readsSummaryTranscriptAndActionItems() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        try fixture.meeting(
            "meeting-2026-03-02-100000",
            summary: LibraryFixture.summary(tldr: "Agreed on the plan.", actionItems: [("You", "Send the draft", "Friday"), ("Alice Example", "Book a room", nil)]),
            turns: [.init(speaker: "speaker_0", start: 0, text: "let us start"), .init(speaker: "speaker_1", start: 5, text: "sure thing")],
            speakers: ["speaker_0": "You", "speaker_1": "Alice Example"])
        let broken = try fixture.meeting("meeting-2026-03-03-100000", turns: [.init(speaker: "speaker_0", start: 0, text: "x")])
        try Data("{".utf8).write(to: broken.appendingPathComponent("summary.json"))
        try Data("not json".utf8).write(to: broken.appendingPathComponent("transcript.json"))

        let library = fixture.library
        let good = try library.resolve("2026-03-02")
        #expect(library.summary(for: good).summary?.tldr == "Agreed on the plan.")
        let transcript = try #require(library.transcript(for: good).transcript)
        #expect(transcript.utterances.map { $0.speakerName ?? $0.speakerId } == ["You", "Alice Example"])
        let items = library.actionItems(in: [good])
        #expect(items.map(\.owner) == ["You", "Alice Example"])
        #expect(items.first?.due == "Friday")

        let bad = try library.resolve("2026-03-03")
        #expect(library.summary(for: bad).summary == nil)
        #expect(library.summary(for: bad).error != nil)
        #expect(library.transcript(for: bad).error != nil)
        #expect(library.actionItems(in: [bad]).isEmpty)
    }

    @Test func transcriptWindowsByOffsetTimeSpeakerAndSize() throws {
        let utterances = (0..<10).map { index in
            Utterance(speakerId: index.isMultiple(of: 2) ? "speaker_0" : "speaker_1",
                      speakerName: index.isMultiple(of: 2) ? "You" : "Them",
                      start: Double(index * 60), end: Double(index * 60 + 30), text: "turn \(index)")
        }
        let transcript = Transcript(utterances: utterances, languageCode: "en", durationSecs: 600)

        let first = TranscriptText.window(transcript, limit: 3, maxCharacters: 10_000)
        #expect(first.lines.map(\.index) == [0, 1, 2])
        #expect(first.nextOffset == 3)
        #expect(first.lines.first?.text == "[00:00:00] You: turn 0")
        let rest = TranscriptText.window(transcript, offset: 8, limit: 3, maxCharacters: 10_000)
        #expect(rest.lines.map(\.index) == [8, 9])
        #expect(rest.nextOffset == nil)

        let timed = TranscriptText.window(transcript, limit: 100, startSeconds: 120, endSeconds: 300, maxCharacters: 10_000)
        #expect(timed.lines.map(\.index) == [2, 3, 4])
        #expect(timed.matchingUtterances == 3)
        let them = TranscriptText.window(transcript, limit: 100, speaker: "them", maxCharacters: 10_000)
        #expect(them.lines.map(\.index) == [1, 3, 5, 7, 9])

        let small = TranscriptText.window(transcript, limit: 100, maxCharacters: 50)
        #expect(small.lines.count == 2)
        #expect(small.cutByCharacters)
        #expect(small.nextOffset == 2)
        // One line longer than the cap still comes back, cut.
        let tiny = TranscriptText.window(transcript, limit: 100, maxCharacters: 10)
        #expect(tiny.lines.count == 1)
        #expect(tiny.lines[0].text.count == 10)
        #expect(tiny.lines[0].text.hasSuffix("…"))
        #expect(tiny.nextOffset == 1)
        #expect(TranscriptText.timestamp(3_725) == "01:02:05")
        #expect(TranscriptText.timestamp(nil) == "--:--:--")
    }
}
