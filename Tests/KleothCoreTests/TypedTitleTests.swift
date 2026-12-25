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
        case diskGoes, diskComes
        /// The title is to be saved: the field is left, a job begins or ends, Kleoth is used again.
        case save
    }

    private static let placeholder = "Recording · Dec 25, 10:00"

    /// The title in the file at the end, and whether the typed one was dropped for another.
    private func run(_ events: [Event]) -> (file: String, isDropped: Bool) { run(Self.placeholder, events) }
    private func run(_ title: String, _ events: [Event]) -> (file: String, isDropped: Bool) {
        var file = title, summary: String?, hasDisk = true, typed: TypedTitle? = TypedTitle(over: title), isDropped = false
        func save() {
            guard hasDisk, let now = typed else { return }
            switch now.verdict(file: file, summary: summary) {
            case .write:
                file = now.text
                typed?.saved()
            case .nothing: break
            case .keepTheOther:
                typed = nil
                isDropped = true
            }
        }
        for event in events {
            switch event {
            case .type(let text): typed?.type(text)
            case .renamedElsewhere(let title): file = title
            case .summarizedElsewhere(let title):
                summary = title
                file = title
            case .jobBegins: typed?.jobBegan(file: hasDisk ? file : nil)
            case .summarized(let title):
                summary = title
                file = title
            case .jobEnds:
                typed?.jobEnded(file: hasDisk ? file : nil)
                save()
            case .diskGoes: hasDisk = false
            case .diskComes: hasDisk = true
            case .save: save()
            }
        }
        return (file, isDropped)
    }

    @Test func nothingInBetween() {
        #expect(run([.type("Harbour"), .save]) == ("Harbour", false))
        #expect(run([.type("Harbour"), .diskGoes, .save, .diskComes, .save]) == ("Harbour", false))
        #expect(run("Harbour", [.type("  "), .save]) == ("Harbour", false))
        #expect(run("Harbour", [.save]) == ("Harbour", false))
    }

    @Test func aRenameElsewhereStays() {
        #expect(run([.type("Harbour"), .diskGoes, .save, .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
        // The disk returns and a job runs before Kleoth looks: the job's end must not take "Yard" for its own work.
        #expect(run([.type("Harbour"), .diskGoes, .renamedElsewhere("Yard"), .diskComes, .jobBegins, .jobEnds]) == ("Yard", true))
        #expect(run([.type("Harbour"), .diskGoes, .renamedElsewhere("Yard"), .diskComes, .jobBegins, .save, .jobEnds]) == ("Yard", true))
        // The same title: nobody has to be told.
        #expect(run([.type("Harbour"), .diskGoes, .renamedElsewhere("Harbour"), .diskComes, .save]) == ("Harbour", false))
        // Nothing was typed over it.
        #expect(run([.renamedElsewhere("Yard"), .save]) == ("Yard", false))
    }

    @Test func aSummarysTitleIsReplaced() {
        #expect(run([.type("Harbour"), .jobBegins, .summarized("The lens"), .jobEnds]) == ("Harbour", false))
        // The field stays open while the summary comes, and then the save fails for a while.
        #expect(run([.jobBegins, .summarized("The lens"), .jobEnds, .type("Harbour"), .diskGoes, .save, .diskComes, .save]) == ("Harbour", false))
        #expect(run([.type("Harbour"), .jobBegins, .summarized("The lens"), .diskGoes, .jobEnds, .diskComes, .save]) == ("Harbour", false))
        // By the command line tool, or on another Mac.
        #expect(run([.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .diskComes, .save]) == ("Harbour", false))
        // Somebody corrected that.
        #expect(run([.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
        // Over a real title a summary writes nothing, so whoever wrote this one meant it.
        #expect(run("Weekly", [.type("Harbour"), .diskGoes, .summarizedElsewhere("The lens"), .diskComes, .save]) == ("The lens", true))
    }

    @Test func afterAJobARenameElsewhereStillStays() {
        #expect(run([.type("Harbour"), .jobBegins, .summarized("The lens"), .diskGoes, .jobEnds, .renamedElsewhere("Yard"), .diskComes, .save])
            == ("Yard", true))
        #expect(run([.type("Harbour"), .save, .type("Harbour 2"), .diskGoes, .save, .renamedElsewhere("Yard"), .diskComes, .save]) == ("Yard", true))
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
