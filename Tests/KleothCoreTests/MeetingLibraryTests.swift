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
        // No audio: no length (meta.json's cost.audio_duration_secs is Scribe's, often doubled).
        #expect(older.durationSeconds == nil)
        #expect(listings.first?.transcriptLabel == nil) // no transcript.json: no tier shown
    }

    @Test func lengthComesFromTheAudioFileLikeHistory() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let dir = try fixture.meeting("meeting-2026-03-07-100000", duration: 9_999)
        try LibraryFixture.writeAudio(seconds: 3, to: dir.appendingPathComponent("meeting.m4a"))
        try fixture.meeting("meeting-2026-03-08-100000", duration: 9_999, audio: 4_096) // not decodable
        let listings = fixture.library.listings()
        let real = try #require(listings.first { $0.id == "meeting-2026-03-07-100000" })
        let seconds = try #require(real.durationSeconds)
        #expect(abs(seconds - 3) < 0.2)
        #expect(listings.first { $0.id == "meeting-2026-03-08-100000" }?.durationSeconds == nil)
        #expect(LibraryJSON.listing(real)["duration_seconds"]?.doubleValue == 3)
    }

    @Test func symlinkedFilesAndFoldersAreNeverRead() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let fm = FileManager.default
        // Outside the meetings folder: a config-like file and another library's meeting.
        let secret = fixture.root.deletingLastPathComponent().appendingPathComponent("secret.json")
        try fixture.write([
            "title": "Outside secret", "participants": ["Leaked Name"], "tldr": "leaked words",
            "names": ["speaker_0": "Leaked Speaker"],
        ], to: secret)
        let outside = try LibraryFixture()
        defer { outside.remove() }
        let other = try outside.meeting("meeting-2026-01-01-100000", title: "Elsewhere", turns: [.init(speaker: "speaker_0", start: 0, text: "outside words")])
        try LibraryFixture.writeAudio(seconds: 2, to: other.appendingPathComponent("meeting.m4a"))

        // Every file a reader opens is a link out; the folder itself is real and holds audio.
        let linked = try fixture.meeting("meeting-2026-08-01-100000", title: nil, audio: 4_096)
        for name in ["meta.json", "summary.json", "speakers.json"] {
            try fm.createSymbolicLink(at: linked.appendingPathComponent(name), withDestinationURL: secret)
        }
        try fm.createSymbolicLink(at: linked.appendingPathComponent("transcript.json"), withDestinationURL: other.appendingPathComponent("transcript.json"))
        // A meeting folder that is a link, and a folder whose only audio is a link.
        try fm.createSymbolicLink(at: fixture.root.appendingPathComponent("meeting-2026-08-02-100000"), withDestinationURL: other)
        let audioOnly = fixture.root.appendingPathComponent("meeting-2026-08-03-100000")
        try fm.createDirectory(at: audioOnly, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: audioOnly.appendingPathComponent("meeting.m4a"), withDestinationURL: other.appendingPathComponent("meeting.m4a"))

        let library = fixture.library
        let listings = library.listings()
        #expect(listings.map(\.id) == ["meeting-2026-08-01-100000"])
        let listing = try #require(listings.first)
        #expect(!listing.hasMetadata && listing.title.hasPrefix("Recording · "))
        #expect(listing.participants.isEmpty && listing.speakers.isEmpty)
        #expect(!listing.hasTranscript && !listing.hasSummary)
        #expect(library.summary(for: listing).summary == nil)
        #expect(library.transcript(for: listing).transcript == nil)
        #expect(throws: MeetingLibraryError.self) { try library.resolve("meeting-2026-08-02-100000") }
        #expect(throws: MeetingLibraryError.self) { try library.resolve(fixture.root.appendingPathComponent("meeting-2026-08-02-100000").path) }

        let index = fixture.index()
        for word in ["secret", "leaked", "outside", "elsewhere"] {
            #expect(index.search(word).results.isEmpty, "\(word)")
        }
    }

    @Test func anOverLongTurnContinuesWhereItWasCut() throws {
        let text = (0..<400).map { "w\($0)" }.joined(separator: " ")
        let transcript = Transcript(utterances: [
            Utterance(speakerId: "speaker_0", speakerName: "You", start: 0, end: 60, text: text),
            Utterance(speakerId: "speaker_1", speakerName: "Them", start: 61, end: 62, text: "ok"),
        ], languageCode: "en", durationSecs: 62)

        var offset = 0
        var characterOffset = 0
        var words: [Substring] = []
        var rounds = 0
        while rounds < 50 {
            rounds += 1
            let window = TranscriptText.window(transcript, offset: offset, characterOffset: characterOffset, limit: 100, maxCharacters: 300)
            #expect(window.text.count <= 300)
            for line in window.lines {
                let body = line.text.split(separator: ":", maxSplits: 1).last ?? ""
                words += body.split(whereSeparator: { $0 == " " || $0 == "…" }).filter { $0.hasPrefix("w") }
            }
            guard let next = window.nextOffset else { break }
            offset = next
            characterOffset = window.nextCharacterOffset ?? 0
            if window.nextCharacterOffset != nil { #expect(next == 0 && window.cutTurn) }
        }
        #expect(words.count == 400)
        #expect(words.first == "w0" && words.last == "w399")
        #expect(Set(words).count == 400)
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
        #expect(items.map(\.done) == [false, false])
        try MeetingTaskStore().set(true, for: ActionItem(owner: "", task: "Book a room"), at: .now, in: good.directory)
        #expect(library.actionItems(in: [good]).map(\.done) == [false, true])
        let ticks = library.ticks(for: good)
        #expect(ticks.isDone(ActionItem(owner: "You", task: "Book a room")) == true)
        try Data("{".utf8).write(to: good.directory.appendingPathComponent("tasks.json"))
        #expect(library.ticks(for: good) == .unreadable)
        #expect(library.actionItems(in: [good]).map(\.done) == [nil, nil])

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
        // One line longer than the cap still comes back, cut, and the rest of it can be read next.
        let tiny = TranscriptText.window(transcript, limit: 100, maxCharacters: 20)
        #expect(tiny.lines.count == 1)
        #expect(tiny.lines[0].text == "[00:00:00] You: tur…")
        #expect(tiny.lines[0].text.hasSuffix("…"))
        #expect(tiny.nextOffset == 0)
        #expect(tiny.nextCharacterOffset != nil)
        let tail = TranscriptText.window(transcript, offset: 0, characterOffset: tiny.nextCharacterOffset ?? 0, limit: 1, maxCharacters: 30)
        #expect(tail.lines.first?.text.contains("…") == true)
        #expect(tail.nextOffset == 1 && tail.nextCharacterOffset == nil)
        #expect(TranscriptText.timestamp(3_725) == "01:02:05")
        #expect(TranscriptText.timestamp(nil) == "--:--:--")
    }
}
