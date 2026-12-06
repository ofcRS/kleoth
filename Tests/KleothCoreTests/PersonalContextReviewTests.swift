import Foundation
import Testing
@testable import KleothCore

/// The review round of `feature/personal-context` (design §11): what must
/// never leave, and the people files' integrity. Invented people and meetings only.
@Suite struct PersonalContextReviewTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-personal-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static let me = MeetingAttendee(name: "Pat Example", email: "pat@example.com", isUser: true, status: "accepted")
    static let bob = MeetingAttendee(name: "Bob Example", email: "bob@example.com", status: "accepted")
    static let dave = MeetingAttendee(name: "Dave Example", email: "dave@example.com", status: "accepted")
    static let carla = MeetingAttendee(name: "Carla Example", email: "carla@example.com", status: "accepted")

    @discardableResult
    func meeting(_ stamp: String, title: String, people: [MeetingAttendee], series: String? = nil,
                 tldr: String? = nil, notes: String? = nil) throws -> URL {
        let dir = root.appendingPathComponent("meeting-\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = String(stamp.prefix(10))
        let time = stamp.dropFirst(11)
        let iso = "\(day)T\(time.prefix(2)):\(time.dropFirst(2).prefix(2)):00Z"
        let context = MeetingContext(calendarTitle: title, calendarSeriesKey: series,
                                     calendarAttendees: [Self.me] + people, calendarNotes: notes)
        let metadata = MeetingMetadata(title: title, date: day, startedAt: iso,
                                       participants: people.compactMap(\.name), context: context)
        try MeetingStore.makeEncoder().encode(metadata).write(to: dir.appendingPathComponent("meta.json"))
        if let tldr {
            try MeetingStore.makeEncoder().encode(MeetingSummary(tldr: tldr, overview: ""))
                .write(to: dir.appendingPathComponent("summary.json"))
        }
        return dir
    }

    func current(_ dir: URL) throws -> ContextMeeting {
        ContextMeeting(folder: dir, metadata: try MeetingStore(baseDir: root).loadMetadata(in: dir), hasSummary: false)
    }

    func inputs(_ dir: URL) throws -> PersonalContextInputs {
        let metadata = try MeetingStore(baseDir: root).loadMetadata(in: dir)
        return PersonalContext(outputDir: root).inputs(meetingDir: dir, metadata: metadata,
                                                       scan: ContextMeetingScan.scan(outputDir: root))
    }

    // MARK: - 1. Earlier meetings only for a meeting everyone here was in

    @Test func aOneToOneNeverReachesAMeetingWithSomeoneElse() throws {
        try meeting("2026-11-10-100000", title: "Private one-to-one", people: [Self.bob], tldr: "Bob's private plans.")
        let now = try meeting("2026-11-27-100000", title: "Planning", people: [Self.bob, Self.dave])
        #expect(EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root)).isEmpty)
        let inputs = try inputs(now)
        #expect(inputs.earlierMeetings.isEmpty)
        // Bob's person line: no title or date of a meeting Dave was not in.
        let bob = try #require(inputs.people.first { $0.name == "Bob Example" })
        #expect(bob.lastTitle == nil)
        #expect(bob.lastMet == nil)
        let text = PersonalContextPrompt.block(inputs, code: "c0dec0dec0de")?.text ?? ""
        #expect(!text.contains("Private one-to-one"))
        #expect(!text.contains("2026-11-10"))
    }

    /// The coordinator's follow-up: a meeting that included everyone here (and
    /// more) may be quoted — Bob was in Bob + Carla's meeting, so Bob's later
    /// one-to-one may see it. Its title is the person line's "last" too.
    @Test func aBiggerEarlierMeetingReachesALaterMeetingOfSomeOfItsPeople() throws {
        try meeting("2026-11-10-100000", title: "Wide sync", people: [Self.bob, Self.carla], tldr: "Carla's numbers.")
        let now = try meeting("2026-11-27-100000", title: "Catch-up", people: [Self.bob])
        let picked = EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root))
        #expect(picked.map(\.meeting.title) == ["Wide sync"])
        #expect(picked.first?.relation == .people)
        let bob = try #require(try inputs(now).people.first { $0.name == "Bob Example" })
        #expect(bob.lastTitle == "Wide sync")
        #expect(bob.lastMet == "2026-11-10")
    }

    /// Ranking: the same series first, then exactly these people, then larger
    /// meetings that included them all; newest first within each.
    @Test func seriesThenTheSamePeopleThenLargerMeetings() throws {
        try meeting("2026-11-03-100000", title: "Weekly sync", people: [Self.bob, Self.dave], series: "series-1", tldr: "S1.")
        try meeting("2026-11-05-100000", title: "Pair", people: [Self.bob], tldr: "Pair.")
        try meeting("2026-11-06-100000", title: "Wide A", people: [Self.bob, Self.carla], tldr: "A.")
        try meeting("2026-11-07-100000", title: "Wide B", people: [Self.bob, Self.dave, Self.carla], tldr: "B.")
        try meeting("2026-11-08-100000", title: "Dave only", people: [Self.dave], tldr: "Not Bob.")
        let now = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.bob], series: "series-1")
        let picked = EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root), limit: 10)
        #expect(picked.map(\.meeting.title) == ["Weekly sync", "Pair", "Wide B", "Wide A"])
        #expect(picked.map(\.relation) == [.series, .people, .people, .people])
        // The default limit keeps the first three.
        #expect(EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root)).count == 3)
    }

    /// Two empty lists match only within one series.
    @Test func aMeetingOfNobodyElseSeesOnlyItsOwnSoloSeries() throws {
        try meeting("2026-11-13-100000", title: "Planning block", people: [], series: "solo", tldr: "Plans.")
        try meeting("2026-11-14-100000", title: "Planning block", people: [Self.bob], series: "solo", tldr: "With Bob.")
        try meeting("2026-11-15-100000", title: "Other solo", people: [], tldr: "Other.")
        let now = try meeting("2026-11-27-100000", title: "Planning block", people: [], series: "solo")
        let picked = EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root))
        #expect(picked.map(\.meeting.day) == ["2026-11-13"])
    }

    @Test func theSamePeopleAreSent() throws {
        try meeting("2026-11-10-100000", title: "Planning", people: [Self.bob, Self.dave], tldr: "Plans.")
        let now = try meeting("2026-11-27-100000", title: "Planning", people: [Self.dave, Self.bob])
        let picked = EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root))
        #expect(picked.map(\.meeting.title) == ["Planning"])
        let bob = try #require(try inputs(now).people.first { $0.name == "Bob Example" })
        #expect(bob.lastTitle == "Planning")
    }

    @Test func aSeriesMeetingWithSomeoneNewIsNotSent() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.bob], series: "series-1", tldr: "Bob only.")
        let now = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.bob, Self.dave], series: "series-1")
        #expect(EarlierMeetings.pick(for: try current(now), among: ContextMeetingScan.scan(outputDir: root)).isEmpty)
    }

    @Test func anAddressNeverMatchesAName() {
        let withAddress = MeetingAttendee(name: "Robin Example", email: "robin.one@example.com")
        let nameOnly = MeetingAttendee(name: "Robin Example", email: nil)
        let other = MeetingAttendee(name: "Robin Example", email: "robin.two@example.com")
        #expect(!withAddress.isSamePerson(as: nameOnly))
        #expect(!nameOnly.isSamePerson(as: other))
        #expect(!withAddress.isSamePerson(as: other))
        #expect(nameOnly.isSamePerson(as: MeetingAttendee(name: "robin example", email: nil)))
    }

    @Test func rebuildAllCountsEachPersonOnce() throws {
        let robinOne = MeetingAttendee(name: "Robin Example", email: "robin.one@example.com")
        let robinByName = MeetingAttendee(name: "Robin Example", email: nil)
        try meeting("2026-11-10-100000", title: "First", people: [robinOne])
        try meeting("2026-11-12-100000", title: "Second", people: [robinByName])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        people.rebuildAll(scan: ContextMeetingScan.scan(outputDir: root))
        let addressFile = try String(contentsOf: people.url(for: robinOne), encoding: .utf8)
        let nameFile = try String(contentsOf: people.url(for: robinByName), encoding: .utf8)
        #expect(addressFile.contains("- Meetings together: 1"))
        #expect(nameFile.contains("- Meetings together: 1"))
        #expect(people.url(for: robinOne) != people.url(for: robinByName))
    }

    // MARK: - 2. What is scrubbed

    @Test func addressesLinkPasswordsAndPasscodesNeverLeave() throws {
        let notes = """
        Agenda: the rollout. Questions to bob@example.com.
        Join: https://zoom.us/j/123456789?pwd=SeCrEtVaLuE&uname=x
        Passcode: 445566
        Dial in: +1 555 0100, PIN: 8642#
        Пароль: 778899
        Agenda item 2: password reset flow
        """
        let block = try #require(PersonalContextPrompt.block(
            PersonalContextInputs(profile: "Reach me at pat@example.com.", eventNotes: notes), code: "c0dec0dec0de"))
        for secret in ["@", "SeCrEtVaLuE", "445566", "8642", "778899"] {
            #expect(!block.text.contains(secret), "\(secret) left the Mac")
        }
        #expect(block.text.contains("| Agenda: the rollout."))
        #expect(block.text.contains("https://zoom.us/j/123456789?pwd=[removed]&uname=x"))
        // A line that only mentions a password, with no code after it, stays.
        #expect(block.text.contains("| Agenda item 2: password reset flow"))
        // Every quoted section: a person's notes and an earlier summary too.
        let person = PersonalContextPerson(name: "Bob Example", earlierMeetings: 1, notes: "Personal: bob.private@example.org")
        let earlier = PersonalContextEarlierMeeting(title: "Sync", date: "2026-11-20", relation: .people,
                                                    tldr: "Send the deck to carla@example.com.", actionItems: [], path: "meeting-x")
        let more = try #require(PersonalContextPrompt.block(PersonalContextInputs(people: [person], earlierMeetings: [earlier]),
                                                           code: "c0dec0dec0de"))
        #expect(!more.text.contains("@"))
    }

    @Test func aPeopleFileWithoutMarkersSendsNoNotesAndGetsThemBack() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.bob])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        try FileManager.default.createDirectory(at: people.files.peopleDirectory, withIntermediateDirectories: true)
        let url = people.url(for: Self.bob)
        // An old file whose marker lines were deleted by hand.
        try Data("""
        # Bob Example

        - E-mail: bob@example.com
        - Meetings together: 1
        - Last met: 2026-11-20 · Weekly sync

        ## Meetings together

        - 2026-11-20 · Weekly sync · meeting-2026-11-20-100000

        ## Notes

        Likes short agendas.

        """.utf8).write(to: url)
        #expect(people.notes(for: Self.bob) == nil, "No markers: nothing is sent as notes.")

        people.update(people: [Self.bob], scan: ContextMeetingScan.scan(outputDir: root))
        let restored = try String(contentsOf: url, encoding: .utf8)
        #expect(restored.hasPrefix(PeopleDirectory.beginLine))
        #expect(restored.components(separatedBy: "\n").filter { $0 == PeopleDirectory.endLine }.count == 1)
        #expect(people.notes(for: Self.bob) == "Likes short agendas.")
    }

    @Test func theParticipantsLineNeverCarriesABareAddress() {
        let transcript = Transcript(utterances: [])
        let metadata = MeetingMetadata(title: "Sync", date: "2026-11-27", participants: ["Alice Example", "bob@example.com"])
        let content = Summarizer.buildUserContent(transcript: transcript, metadata: metadata, preferredSpellings: [])
        #expect(content.contains("Participants: Alice Example, bob\n"))
        #expect(!content.contains("@"))
    }

    // MARK: - 3. Markers are whole lines

    @Test func aMarkerInANameCannotEndKleothsPart() throws {
        let tricky = MeetingAttendee(name: "Eve <!-- kleoth:end --> Example -->", email: "eve@example.com")
        try meeting("2026-11-20-100000", title: "Sync <!-- kleoth:end -->", people: [tricky])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        let scan = ContextMeetingScan.scan(outputDir: root)
        people.update(people: [tricky], scan: scan)
        let url = people.url(for: tricky)
        let first = try String(contentsOf: url, encoding: .utf8)
        try meeting("2026-11-27-100000", title: "Second", people: [tricky])
        people.update(people: [tricky], scan: ContextMeetingScan.scan(outputDir: root))
        let second = try String(contentsOf: url, encoding: .utf8)
        #expect(second.count < first.count + 200, "The file does not grow by a copy each rewrite.")
        #expect(second.components(separatedBy: "\n").filter { $0 == PeopleDirectory.endLine }.count == 1)
        #expect(people.notes(for: tricky) == nil, "Nothing of Kleoth's leaks into the user's notes.")
    }

    // MARK: - 5. One file per address

    @Test func similarAddressesGetTheirOwnFiles() throws {
        let dot = MeetingAttendee(name: "J Smith", email: "j.smith@example.com")
        let underscore = MeetingAttendee(name: "J Smith", email: "j_smith@example.com")
        #expect(PeopleDirectory.slug(for: dot) != PeopleDirectory.slug(for: underscore))
        #expect(PeopleDirectory.slug(for: dot) == PeopleDirectory.slug(for: dot))

        // A file that names another address is never merged into.
        try meeting("2026-11-20-100000", title: "Sync", people: [dot])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        try FileManager.default.createDirectory(at: people.files.peopleDirectory, withIntermediateDirectories: true)
        let foreign = "\(PeopleDirectory.beginLine)\n# J Smith\n\n- E-mail: j_smith@example.com\n\(PeopleDirectory.endLine)\n\nTheirs.\n"
        try Data(foreign.utf8).write(to: people.url(for: dot))
        #expect(people.update(people: [dot], scan: ContextMeetingScan.scan(outputDir: root)).isEmpty)
        #expect(try String(contentsOf: people.url(for: dot), encoding: .utf8) == foreign)
        #expect(people.notes(for: dot) == nil)
    }

    // MARK: - 6. Old meetings recover the whole event

    @Test func aRecoveredLookupFillsAContextWithoutCalendarFields() {
        let facts = CalendarEventFacts(
            title: "Weekly sync", start: Date(timeIntervalSince1970: 1_800_000_000),
            end: Date(timeIntervalSince1970: 1_800_001_800), otherAttendees: 1, eventId: "evt-1", seriesKey: "evt-1",
            calendarName: "Work", attendees: [Self.me, Self.bob], organizer: Self.bob, notes: "Agenda.")
        let bare = MeetingContext(startedFrom: "menu", appName: "Zoom")
        let filled = MeetingContext.recovered(bare, facts: facts)
        #expect(filled?.calendarTitle == "Weekly sync")
        #expect(filled?.calendarEventId == "evt-1")
        #expect(filled?.calendarAttendees == [Self.me, Self.bob])
        #expect(filled?.calendarNotes == "Agenda.")
        #expect(filled?.appName == "Zoom", "What was there stays.")
        #expect(MeetingContext.recovered(nil, facts: facts)?.calendarSeriesKey == "evt-1")
        // A context that already names an event is never rewritten.
        let named = MeetingContext(calendarTitle: "Other")
        #expect(MeetingContext.recovered(named, facts: facts)?.calendarTitle == "Other")
        #expect(MeetingContext.recovered(named, facts: facts)?.calendarEventId == nil)
        #expect(MeetingContext.recovered(bare, facts: nil) == bare)
    }

    /// Item 14: a colleague's event keeps no people and no notes.
    @Test func anEventThatIsNotTheUsersKeepsNoPeopleOrNotes() {
        let facts = CalendarEventFacts(
            title: "Colleague's 1:1", participants: ["Bob Example"], start: Date(timeIntervalSince1970: 1_800_000_000),
            end: Date(timeIntervalSince1970: 1_800_001_800), otherAttendees: 1, eventId: "evt-9",
            attendees: [Self.bob], organizer: Self.bob, notes: "Private agenda.")
        let stripped = facts.withoutPeopleAndNotes()
        #expect(stripped.title == "Colleague's 1:1")
        #expect(stripped.participants.isEmpty && stripped.attendees.isEmpty)
        #expect(stripped.organizer == nil && stripped.notes == nil)
        var context = MeetingContext()
        context.fill(from: stripped)
        #expect(context.calendarAttendees == nil && context.calendarNotes == nil && context.calendarOrganizer == nil)
    }

    // MARK: - 7, 9, 10

    @Test func aTrailingSlashDoesNotCountTheMeetingTwice() throws {
        let dir = try meeting("2026-11-27-100000", title: "Sync", people: [Self.bob])
        // The scan lists the folder with a trailing slash; this one has none.
        let slashed = URL(fileURLWithPath: dir.path, isDirectory: false)
        #expect(!slashed.path.hasSuffix("/") && slashed.standardizedFileURL != dir.standardizedFileURL)
        let metadata = try MeetingStore(baseDir: root).loadMetadata(in: dir)
        _ = PersonalContext(outputDir: root).prepare(meetingDir: slashed, metadata: metadata)
        let file = try String(contentsOf: PeopleDirectory(files: PersonalContextFiles(outputDir: root)).url(for: Self.bob), encoding: .utf8)
        #expect(file.contains("- Meetings together: 1"))
    }

    @Test func aBackgroundThatWouldOverflowIsDroppedNotFatal() async throws {
        let metadata = MeetingMetadata(title: "Long", date: "2026-11-27")
        let base = Summarizer.buildUserContent(
            transcript: Transcript(utterances: [Utterance(speakerId: "speaker_0", text: "")]), metadata: metadata,
            preferredSpellings: []).count
        let near = Transcript(utterances: [Utterance(
            speakerId: "speaker_0", text: String(repeating: "x", count: (Summarizer.tokenLimit + 1) * 4 - 3_000 - base))])
        let answer = #"{"title":"Long","tldr":"A long talk about the rollout plan.","overview":"The rollout plan, in detail.","action_items":[],"per_speaker_highlights":[]}"#
        let client = MockChatClient(results: [.success(ChatCompletion(content: answer, finishReason: "stop"))])
        var summarizer = Summarizer(client: client)
        // Set directly, the block is dropped inside `summarize` rather than failing it as too long.
        summarizer.background = "BACKGROUND " + String(repeating: "b", count: 6_000)
        _ = try await summarizer.summarize(transcript: near, metadata: metadata)
        #expect(!(try #require(client.calls.first).messages[1].content.contains("BACKGROUND")))
        // `carry` says so, and `context.json` records it.
        let dropped = summarizer.carry(background: "BACKGROUND " + String(repeating: "b", count: 6_000), transcript: near, metadata: metadata)
        #expect(dropped)
        #expect(summarizer.background == nil)
        let block = PersonalContextBlock(text: "BACKGROUND", sources: [
            PersonalContextSource(kind: "profile", path: "context/me.md", characters: 10, status: "sent")])
        PersonalContext.recordSummary(block, leftOut: PersonalContextRecord.transcriptTooLong, metadata: metadata, in: root)
        let record = try #require(PersonalContextRecord.load(in: root))
        #expect(record.leftOut == "transcript_too_long")
        #expect(record.block.isEmpty && record.characters == 0)
        #expect(record.sources.map(\.status) == ["left_out"])
        #expect(try String(contentsOf: root.appendingPathComponent("context.json"), encoding: .utf8).contains("\"left_out\" : \"transcript_too_long\""))
    }

    @Test func aBackgroundThatWouldOverflowIsDropped() {
        let metadata = MeetingMetadata(title: "Long", date: "2026-11-27")
        func transcript(_ letters: Int) -> Transcript {
            Transcript(utterances: [Utterance(speakerId: "speaker_0", text: String(repeating: "x", count: letters))])
        }
        let base = Summarizer.buildUserContent(transcript: transcript(0), metadata: metadata, preferredSpellings: []).count
        // The guard throws from (tokenLimit + 1) × 4 characters: this one sits 3,000 under it.
        let nearTheLimit = transcript((Summarizer.tokenLimit + 1) * 4 - 3_000 - base)
        var summarizer = Summarizer(client: MockChatClient(results: []))
        summarizer.background = String(repeating: "b", count: 6_000)
        #expect(!summarizer.backgroundFits(transcript: nearTheLimit, metadata: metadata))
        summarizer.background = String(repeating: "b", count: 1_000)
        #expect(summarizer.backgroundFits(transcript: nearTheLimit, metadata: metadata))
        summarizer.background = nil
        #expect(summarizer.backgroundFits(transcript: nearTheLimit, metadata: metadata))
    }

    @Test func declinedPeopleAreNotTheMeetingsPeople() {
        let declined = MeetingAttendee(name: "Dave Example", email: "dave@example.com", status: "declined")
        let context = MeetingContext(calendarAttendees: [Self.me, Self.bob, declined])
        #expect(context.otherPeople == [Self.bob])
        // All declined: no people, and the stored names are not used instead.
        let metadata = MeetingMetadata(title: "Sync", date: "2026-11-27", participants: ["Dave Example"],
                                       context: MeetingContext(calendarAttendees: [Self.me, declined]))
        #expect(ContextMeeting(folder: root, metadata: metadata, hasSummary: false).people.isEmpty)
    }
}
