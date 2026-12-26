import Foundation
import Testing
@testable import KleothCore

/// What becomes of a typed title, over the orders in which a missing disk, a rename elsewhere, a summary and a save can come.
@Suite struct TypedTitleTests {
    enum Event {
        /// The field is opened, or opened again with a title that waited.
        case type(String)
        /// Another Mac, by hand.
        case renamedElsewhere(String)
        /// Another Mac or the command line tool wrote a summary.
        case summarizedElsewhere(String)
        case jobBegins, jobEnds
        /// Kleoth's own job.
        case summarized(String)
        /// The same, with a title that isn't the summary's: the calendar's.
        case named(String)
        case diskGoes, diskComes
        /// The title is to be saved: the field is left, a job begins or ends, Kleoth is used again or quits.
        case save
    }

    private static let placeholder = "Recording · Dec 25, 10:00"

    /// The title in the file at the end, and whether the typed one was dropped for another. The files are real: what the store writes
    /// isn't always what was typed.
    private func run(_ events: [Event]) throws -> (file: String, isDropped: Bool) { try run(Self.placeholder, events) }
    private func run(_ title: String, _ events: [Event]) throws -> (file: String, isDropped: Bool) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("typed-title-\(UUID().uuidString)")
        let dir = base.appendingPathComponent("meeting-2026-01-05-100000"), store = MeetingStore(baseDir: base)
        defer { try? FileManager.default.removeItem(at: base) }
        func write(_ title: String, summary: String?) throws {
            try store.save(in: dir, raw: nil, transcript: Transcript(utterances: [Utterance(speakerId: "speaker_0", text: "the lens")]),
                           summary: summary.map { MeetingSummary(title: $0, tldr: "The lens.", overview: "", actionItems: [], perSpeakerHighlights: []) },
                           summaryMarkdown: nil, speakerMap: nil, metadata: MeetingMetadata(title: title, date: "2026-01-05"))
        }
        func file() throws -> String { try store.loadMetadata(in: dir).title }
        try write(title, summary: nil)

        var hasDisk = true, typed: TypedTitle? = TypedTitle(over: title), isDropped = false
        func save() throws {
            guard hasDisk, let now = typed else { return }
            switch try store.renameMeeting(in: dir, to: now) {
            case .write: typed?.saved()
            case .nothing: break
            case .keepTheOther:
                typed = nil
                isDropped = true
            }
        }
        for event in events {
            switch event {
            case .type(let text): typed?.type(text)
            case .renamedElsewhere(let title), .named(let title): try store.renameMeeting(in: dir, to: title)
            case .summarizedElsewhere(let title), .summarized(let title): try write(title, summary: title)
            case .jobBegins: typed?.jobBegan(file: hasDisk ? try file() : nil)
            case .jobEnds:
                typed?.jobEnded(file: hasDisk ? try file() : nil)
                try save()
            case .diskGoes: hasDisk = false
            case .diskComes: hasDisk = true
            case .save: try save()
            }
        }
        return (try file(), isDropped)
    }

    @Test func nothingInBetween() throws {
        #expect(try run([.type("Harbour"), .save]) == ("Harbour", false))
        #expect(try run([.type("Harbour"), .diskGoes, .save, .diskComes, .save]) == ("Harbour", false))
        #expect(try run("Harbour", [.type("  "), .save]) == ("Harbour", false))
        #expect(try run("Harbour", [.save]) == ("Harbour", false))
    }

    @Test func aRenameElsewhereStays() throws {
        #expect(try run([.type("Harbour"), .diskGoes, .save, .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
        // The disk returns and a job runs before Kleoth looks: the job's end must not take "Yard" for its own work.
        #expect(try run([.type("Harbour"), .diskGoes, .renamedElsewhere("Yard"), .diskComes, .jobBegins, .jobEnds]) == ("Yard", true))
        #expect(try run([.type("Harbour"), .diskGoes, .renamedElsewhere("Yard"), .diskComes, .jobBegins, .save, .jobEnds]) == ("Yard", true))
        // The same title: nobody has to be told.
        #expect(try run([.type("Harbour"), .diskGoes, .renamedElsewhere("Harbour"), .diskComes, .save]) == ("Harbour", false))
        // Nothing was typed over it.
        #expect(try run([.renamedElsewhere("Yard"), .save]) == ("Yard", false))
    }

    @Test func aSummarysTitleIsReplaced() throws {
        #expect(try run([.type("Harbour"), .jobBegins, .summarized("The lens"), .jobEnds]) == ("Harbour", false))
        // The field stays open while the summary comes, and then the save fails for a while.
        #expect(try run([.jobBegins, .summarized("The lens"), .jobEnds, .type("Harbour"), .diskGoes, .save, .diskComes, .save]) == ("Harbour", false))
        #expect(try run([.type("Harbour"), .jobBegins, .summarized("The lens"), .diskGoes, .jobEnds, .diskComes, .save]) == ("Harbour", false))
        // By the command line tool, or on another Mac.
        #expect(try run([.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .diskComes, .save]) == ("Harbour", false))
        // Somebody corrected that.
        #expect(try run([.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
        // Over a real title a summary writes nothing, so whoever wrote this one meant it.
        #expect(try run("Weekly", [.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .diskComes, .save]) == ("The lens", true))
    }

    @Test func afterAJobARenameElsewhereStillStays() throws {
        #expect(try run([.type("Harbour"), .jobBegins, .summarized("The lens"), .diskGoes, .jobEnds, .renamedElsewhere("Yard"), .diskComes, .save])
            == ("Yard", true))
        #expect(try run([.type("Harbour"), .save, .type("Harbour 2"), .diskGoes, .save, .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
    }

    /// The file gets the title without the spaces around it. The field keeps them: the user may be typing on.
    @Test func spacesAroundATitle() throws {
        for typed in ["Harbour ", " Harbour", "\tHarbour\n", " \n Harbour\t "] {
            #expect(try run([.type(typed), .save]) == ("Harbour", false))
            // Saved as a job begins, typed on while it runs.
            #expect(try run([.type(typed), .save, .jobBegins, .type("Harbour call"), .jobEnds, .save]) == ("Harbour call", false))
            #expect(try run([.type(typed), .save, .type("Harbour call"), .save]) == ("Harbour call", false))
            #expect(try run([.type(typed), .save, .type("Harbour call"), .diskGoes, .save, .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
        }
        // In the file, by another program.
        #expect(try run(" Weekly ", [.type("Harbour"), .save]) == ("Harbour", false))
        #expect(try run(" Weekly ", [.type("Weekly"), .save]) == (" Weekly ", false))
        // Emptied: the old one stays, also after one that was saved.
        for nothing in ["", " ", "\t\n"] {
            #expect(try run("Weekly", [.type(nothing), .save]) == ("Weekly", false))
            #expect(try run("Weekly", [.type("Harbour "), .save, .type(nothing), .save]) == ("Harbour", false))
            #expect(try run([.type(nothing), .jobBegins, .summarized("The lens"), .jobEnds]) == ("The lens", false))
        }
        // Between two words, as a job on the meeting ends.
        var title = TypedTitle(over: "Weekly")
        title.type("Harbour ")
        title.saved()
        title.jobBegan(file: "Harbour")
        title.jobEnded(file: "Harbour")
        #expect(title.text == "Harbour ")
    }

    /// Kleoth quits before its own job is done.
    @Test func aQuitDuringAJob() throws {
        #expect(try run([.type("Harbour"), .jobBegins, .named("Team sync"), .save]) == ("Harbour", false))
        #expect(try run([.jobBegins, .named("Team sync"), .type("Harbour"), .save]) == ("Harbour", false))
        // It had another title before the job began.
        #expect(try run([.type("Harbour"), .diskGoes, .renamedElsewhere("Yard"), .diskComes, .jobBegins, .save]) == ("Yard", true))
    }

    /// An open field nobody typed in shows the meeting's new title, and doesn't write the old one back.
    @Test func anUntouchedFieldFollows() {
        var title = TypedTitle(over: "Recording · Dec 25, 10:00")
        title.jobBegan(file: "Recording · Dec 25, 10:00")
        title.jobEnded(file: "The lens")
        #expect(title.text == "The lens" && title.verdict(file: "The lens", summary: "The lens") == .nothing)
        title.type("Harbour")
        #expect(title.verdict(file: "The lens", summary: nil) == .write)
    }

    @Test func theStoreComparesAndWrites() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("typed-title-\(UUID().uuidString)")
        let dir = base.appendingPathComponent("meeting-2026-01-05-100000")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = MeetingStore(baseDir: base)
        let turns = Transcript(utterances: [Utterance(speakerId: "speaker_0", text: "the lens")])
        try store.save(in: dir, raw: nil, transcript: turns, summary: nil, summaryMarkdown: nil, speakerMap: nil,
                       metadata: MeetingMetadata(title: "Weekly", date: "2026-01-05"))
        var title = TypedTitle(over: "Weekly")
        title.type(" Harbour ")
        #expect(try store.renameMeeting(in: dir, to: title) == .write)
        #expect(try store.loadMetadata(in: dir).title == "Harbour")
        try store.renameMeeting(in: dir, to: "Yard")
        #expect(try store.renameMeeting(in: dir, to: title) == .keepTheOther)
        #expect(try store.loadMetadata(in: dir).title == "Yard")
        try FileManager.default.removeItem(at: dir)
        #expect(throws: (any Error).self) { try store.renameMeeting(in: dir, to: title) }
    }
}
