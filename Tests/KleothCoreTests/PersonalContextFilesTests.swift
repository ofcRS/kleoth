import Foundation
import Testing
@testable import KleothCore

/// Personal context on disk (design §2.2–§2.3): the people files, the meeting
/// scan, which earlier meetings are picked, `prepare` and `context.json`.
/// Every meeting, person and address here is invented.
@Suite struct PersonalContextFilesTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-personal-context-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static let anna = MeetingAttendee(name: "Anna Example", email: "anna@example.com", status: "accepted")
    static let boris = MeetingAttendee(name: "Boris Example", email: "boris@example.com", status: "accepted")
    static let carla = MeetingAttendee(name: "Carla Example", email: "carla@example.com")
    static let me = MeetingAttendee(name: "Pat Example", email: "pat@example.com", isUser: true, status: "accepted")

    /// A meeting folder with `meta.json` (and `summary.json` when `tldr` is given).
    @discardableResult
    func meeting(_ stamp: String, title: String, people: [MeetingAttendee], series: String? = nil,
                 tldr: String? = nil, items: [ActionItem] = [], notes: String? = nil) throws -> URL {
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
            let summary = MeetingSummary(tldr: tldr, overview: "", actionItems: items)
            try MeetingStore.makeEncoder().encode(summary).write(to: dir.appendingPathComponent("summary.json"))
        }
        return dir
    }

    func metadata(in dir: URL) throws -> MeetingMetadata {
        try MeetingStore(baseDir: root).loadMetadata(in: dir)
    }

    // MARK: - Profile

    @Test func theTemplateIsCreatedOnceAndSendsNothing() throws {
        let files = PersonalContextFiles(outputDir: root)
        #expect(try files.createProfileIfMissing())
        #expect(files.readProfile() == nil, "Headings and comments only: nothing to send.")
        try Data("# About me\n\nI lead the billing team.\n".utf8).write(to: files.profileURL)
        #expect(try files.createProfileIfMissing() == false)
        #expect(files.readProfile() == "# About me\n\nI lead the billing team.")
    }

    // MARK: - Slugs and people files

    @Test func slugsAreStableAndPlain() {
        #expect(PeopleDirectory.slug(for: Self.anna) == "anna-example-com")
        #expect(PeopleDirectory.slug(for: MeetingAttendee(name: "Zoë O'Example", email: nil)) == "zoe-o-example")
        #expect(PeopleDirectory.slug(for: MeetingAttendee(name: "Анна Пример", email: nil)) == "anna-primer")
        let long = MeetingAttendee(name: String(repeating: "a", count: 200), email: nil)
        #expect(PeopleDirectory.slug(for: long).count == PeopleDirectory.slugLimit)
        let symbols = MeetingAttendee(name: "★★★", email: nil)
        let slug = PeopleDirectory.slug(for: symbols)
        #expect(slug.hasPrefix("person-"))
        #expect(slug == PeopleDirectory.slug(for: symbols), "The same on every run.")
    }

    @Test func aPersonFileListsTheMeetingsAndKeepsTheUsersNotes() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna, Self.boris])
        let newest = try meeting("2026-11-27-100000", title: "Planning", people: [Self.anna])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        let scan = ContextMeetingScan.scan(outputDir: root)
        #expect(people.update(people: [Self.anna], scan: scan).count == 1)

        let url = people.url(for: Self.anna)
        var text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("# Anna Example"))
        #expect(text.contains("- Meetings together: 2"))
        #expect(text.contains("- Last met: 2026-11-27 · Planning"))
        #expect(text.contains("- 2026-11-27 · Planning · meeting-2026-11-27-100000"))
        #expect(people.notes(for: Self.anna) == nil, "A new file has no notes of the user's.")

        // The user writes below the end marker; a later rewrite keeps it whole.
        text += "Owns the invoices service.\nPrefers mornings.\n"
        try Data(text.utf8).write(to: url)
        try meeting("2026-12-01-100000", title: "Retro", people: [Self.anna])
        #expect(people.update(people: [Self.anna], scan: ContextMeetingScan.scan(outputDir: root)).count == 1)
        let rewritten = try String(contentsOf: url, encoding: .utf8)
        #expect(rewritten.contains("- Meetings together: 3"))
        #expect(rewritten.hasSuffix("Owns the invoices service.\nPrefers mornings.\n"))
        #expect(people.notes(for: Self.anna) == "Owns the invoices service.\nPrefers mornings.")
        _ = newest
    }

    @Test func nothingNewWritesNothing() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        let scan = ContextMeetingScan.scan(outputDir: root)
        #expect(people.update(people: [Self.anna], scan: scan).count == 1)
        #expect(people.update(people: [Self.anna], scan: scan).isEmpty)
    }

    @Test func aFileWithoutItsMarkersIsTheUsersAndLeftAlone() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        try FileManager.default.createDirectory(at: people.files.peopleDirectory, withIntermediateDirectories: true)
        let mine = "# Anna\n\nMy own file.\n"
        try Data(mine.utf8).write(to: people.url(for: Self.anna))
        #expect(people.update(people: [Self.anna], scan: ContextMeetingScan.scan(outputDir: root)).isEmpty)
        #expect(try String(contentsOf: people.url(for: Self.anna), encoding: .utf8) == mine)
    }

    @Test func aLargeMeetingWritesNoPeopleFiles() throws {
        let crowd = (1...16).map { MeetingAttendee(name: "Person \($0)", email: "person\($0)@example.com") }
        try meeting("2026-11-20-100000", title: "All hands", people: crowd)
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        #expect(people.update(people: crowd, scan: ContextMeetingScan.scan(outputDir: root)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: people.files.peopleDirectory.path))
    }

    @Test func rebuildAllMakesOneFilePerPerson() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna, Self.boris])
        try meeting("2026-11-27-100000", title: "Planning", people: [Self.anna, Self.carla])
        let people = PeopleDirectory(files: PersonalContextFiles(outputDir: root))
        let written = people.rebuildAll(scan: ContextMeetingScan.scan(outputDir: root))
        #expect(Set(written.map(\.lastPathComponent)) == ["anna-example-com.md", "boris-example-com.md", "carla-example-com.md"])
        #expect(people.rebuildAll(scan: ContextMeetingScan.scan(outputDir: root)).isEmpty, "Nothing new: no byte changes.")
    }

    // MARK: - Scan and earlier meetings

    @Test func theScanSkipsTheContextFolderAndFoldersWithoutMeta() throws {
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("context/people"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dictations"), withIntermediateDirectories: true)
        let scan = ContextMeetingScan.scan(outputDir: root)
        #expect(scan.map(\.title) == ["Weekly sync"])
        #expect(scan[0].people == [Self.anna], "The user is never one of the people.")
    }

    @Test func theSameSeriesComesFirst() throws {
        try meeting("2026-11-06-100000", title: "Weekly sync", people: [Self.anna], series: "series-1", tldr: "One.")
        try meeting("2026-11-13-100000", title: "Weekly sync", people: [Self.anna], series: "series-1", tldr: "Two.")
        try meeting("2026-11-20-100000", title: "Side chat", people: [Self.anna], tldr: "Other.")
        try meeting("2026-11-24-100000", title: "Weekly sync", people: [Self.anna], series: "series-1")   // no summary
        let current = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.anna], series: "series-1")
        try meeting("2026-12-04-100000", title: "Weekly sync", people: [Self.anna], series: "series-1", tldr: "Later.")

        let scan = ContextMeetingScan.scan(outputDir: root)
        let this = ContextMeeting(folder: current, metadata: try metadata(in: current), hasSummary: false)
        let picked = EarlierMeetings.pick(for: this, among: scan)
        #expect(picked.map(\.meeting.day) == ["2026-11-13", "2026-11-06"], "Only earlier ones, with a summary, newest first.")
        #expect(picked.allSatisfy { $0.relation == .series })
    }

    @Test func withoutASeriesStrongOverlapCounts() throws {
        try meeting("2026-11-10-100000", title: "Pair", people: [Self.anna, Self.boris], tldr: "Pair.")
        try meeting("2026-11-12-100000", title: "Wide", people: [Self.anna, Self.carla, Self.boris,
                                                                  MeetingAttendee(name: "Dan Example", email: "dan@example.com"),
                                                                  MeetingAttendee(name: "Eve Example", email: "eve@example.com")],
                    tldr: "Wide.")
        try meeting("2026-11-14-100000", title: "Other", people: [Self.carla], tldr: "Other.")
        let current = try meeting("2026-11-27-100000", title: "Catch-up", people: [Self.anna, Self.boris])
        let this = ContextMeeting(folder: current, metadata: try metadata(in: current), hasSummary: false)
        let picked = EarlierMeetings.pick(for: this, among: ContextMeetingScan.scan(outputDir: root))
        #expect(picked.map(\.meeting.title) == ["Pair"], "2 of 5 shared is under half; no one shared is nothing.")
        #expect(picked.first?.relation == .people)
    }

    @Test func overlapMatchesByNameWhenAnAddressIsMissing() {
        let byName = [MeetingAttendee(name: "anna example", email: nil)]
        #expect(EarlierMeetings.overlaps([Self.anna], byName))
        #expect(!EarlierMeetings.overlaps([Self.anna], [Self.boris]))
    }

    // MARK: - prepare and context.json

    @Test func prepareBuildsTheBlockAndWritesThePeopleFiles() throws {
        let files = PersonalContextFiles(outputDir: root)
        try files.createProfileIfMissing()
        try Data("I lead the billing team.\n".utf8).write(to: files.profileURL)
        try meeting("2026-11-20-100000", title: "Weekly sync", people: [Self.anna], series: "series-1",
                    tldr: "The billing page moves on Friday.",
                    items: [ActionItem(owner: "Anna Example", task: "Send the draft", due: "Friday")])
        let current = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.anna], series: "series-1",
                                  notes: "Agenda: the launch plan.")

        let context = PersonalContext(outputDir: root)
        let block = try #require(context.prepare(meetingDir: current, metadata: try metadata(in: current), code: "c0dec0dec0de"))
        #expect(block.text.contains("| I lead the billing team."))
        #expect(block.text.contains("| Agenda: the launch plan."))
        #expect(block.text.contains("| Anna Example: 1 earlier meeting with the user, the last on 2026-11-20 (“Weekly sync”)."))
        #expect(block.text.contains("| 2026-11-20 · Weekly sync (the same calendar series)"))
        #expect(block.text.contains("| Action items: Anna Example: Send the draft (due Friday)"))
        #expect(!block.text.contains("@"))
        #expect(block.sources.map(\.kind) == ["profile", "event_notes", "person", "earlier_meeting"])
        #expect(block.sources.first?.path == "context/me.md")
        #expect(block.sources.last?.path == "meeting-2026-11-20-100000")
        #expect(FileManager.default.fileExists(atPath: context.people.url(for: Self.anna).path))
        let annaFile = try String(contentsOf: context.people.url(for: Self.anna), encoding: .utf8)
        #expect(annaFile.contains("- Meetings together: 2"), "The meeting being summarized counts too.")
    }

    @Test func nothingToSendIsNoBlock() throws {
        let current = try meeting("2026-11-27-100000", title: "Solo", people: [])
        #expect(PersonalContext(outputDir: root).prepare(meetingDir: current, metadata: try metadata(in: current)) == nil)
    }

    @Test func anAddressIsNeverAName() throws {
        let bare = MeetingAttendee(name: nil, email: "anna@example.com")
        #expect(PersonalContext.blockName(bare) == "anna")
        #expect(PersonalContext.blockName(Self.anna) == "Anna Example")
    }

    @Test func theRecordIsWrittenAndRemoved() throws {
        let dir = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.anna])
        var metadata = try metadata(in: dir)
        metadata.summaryProvider = "openrouter"
        metadata.model = "example/model"
        let block = PersonalContextBlock(text: "BACKGROUND", sources: [PersonalContextSource(kind: "profile", path: "context/me.md", characters: 10, status: "sent")])
        PersonalContext.recordSummary(block, metadata: metadata, in: dir, now: Date(timeIntervalSince1970: 1_800_000_000))

        let data = try Data(contentsOf: dir.appendingPathComponent("context.json"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["written_at", "summary_provider", "model", "characters", "block", "sources"])
        let record = try #require(PersonalContextRecord.load(in: dir))
        #expect(record.block == "BACKGROUND")
        #expect(record.characters == 10)
        #expect(record.sources.first?.kind == "profile")

        PersonalContext.recordSummary(nil, metadata: metadata, in: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("context.json").path))
    }

    @Test func theRecordMovesWithItsSummary() throws {
        let dir = try meeting("2026-11-27-100000", title: "Weekly sync", people: [Self.anna], tldr: "Done.")
        let store = MeetingStore(baseDir: root)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("transcript.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("context.json"))
        try store.archiveActiveVariant(in: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("context.json").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("variants/\(TranscriptTier.local)/context.json").path))

        try store.removeTranscription(in: dir, trash: false)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("variants").path))
    }

    // MARK: - Settings

    @Test func theSwitchIsOnOnlyAsTheStringTrue() {
        #expect(Settings.load(config: [:]).personalContext == false)
        #expect(Settings.load(config: ["personal_context": "yes"]).personalContext == false)
        #expect(Settings.load(config: ["personal_context": "true"]).personalContext == true)
    }
}
