import Foundation
import Testing
@testable import KleothCore

@Suite struct MeetingListFactsTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("facts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String, _ files: [String: String]) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (file, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(file)) }
        return dir
    }

    private let meta = #"{"title": "Harbour call", "date": "2026-12-22", "participants": ["Ines Berg", "wren@example.com"], "consent_acknowledged": true, "context": {"calendar_series_key": "weekly"}}"#
    private func summary(_ tldr: String = "The lens arrives on Thursday. The light is on by Friday.") -> String {
        """
        {"tldr": "\(tldr)", "overview": "", "per_speaker_highlights": [], "action_items": [
          {"task": "Call the harbour office", "owner": "Wren"}, {"task": "Send the notice", "owner": "you"},
          {"task": "Order filters", "owner": "Ines Berg"}, {"task": "Nobody's", "owner": "unassigned"}, {"task": " ", "owner": "you"}]}
        """
    }

    @Test func whatARowShows() async throws {
        let dir = try folder("a", ["meta.json": meta, "summary.json": summary(), "speakers.json": #"{"names": {"speaker_0": "You", "speaker_1": "Pell", "speaker_2": "Them"}}"#])
        let fact = await MeetingListFacts().read([dir], userName: "Wren")[dir.path]
        #expect(fact == MeetingListFact(people: ["Ines Berg", "wren", "Pell"], firstSentence: "The lens arrives on Thursday.", openTasksForYou: 2, seriesKey: "weekly"))
    }

    @Test func aTickedTaskIsNotOpen() async throws {
        let dir = try folder("a", ["meta.json": meta, "summary.json": summary()])
        try MeetingTaskStore().set(true, for: ActionItem(owner: "you", task: "Send the notice", due: nil), at: Date(), in: dir)
        #expect(await MeetingListFacts().read([dir], userName: "Wren")[dir.path]?.openTasksForYou == 1)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("tasks.json"))
        #expect(await MeetingListFacts().read([dir], userName: "Wren")[dir.path]?.openTasksForYou == 2)
    }

    @Test func anotherNameAnotherOwner() async throws {
        let dir = try folder("a", ["summary.json": summary()]), facts = MeetingListFacts()
        #expect(await facts.read([dir], userName: "Wren")[dir.path]?.openTasksForYou == 2)
        #expect(await facts.read([dir], userName: "")[dir.path]?.openTasksForYou == 1)
    }

    @Test func onlyWhatChangedIsReadAgain() async throws {
        let a = try folder("a", ["meta.json": meta, "summary.json": summary()]), b = try folder("b", ["meta.json": meta]), facts = MeetingListFacts()
        _ = await facts.read([a, b], userName: "Wren")
        #expect(await facts.filesRead == 2)
        _ = await facts.read([a, b], userName: "Wren")
        #expect(await facts.filesRead == 2)
        try Data(summary("Shorter.").utf8).write(to: a.appendingPathComponent("summary.json"))
        #expect(await facts.read([a, b], userName: "Wren")[a.path]?.firstSentence == "Shorter.")
        #expect(await facts.filesRead == 3)
        // A part of the list first: the others are not forgotten by it, only by `forget`.
        _ = await facts.read([a], userName: "Wren")
        _ = await facts.read([a, b], userName: "Wren")
        #expect(await facts.filesRead == 3)
    }

    @Test func nothingIsReadThroughALink() async throws {
        let secret = root.appendingPathComponent("elsewhere.json")
        try Data(summary().utf8).write(to: secret)
        let dir = try folder("a", ["meta.json": meta])
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("summary.json"), withDestinationURL: secret)
        let fact = await MeetingListFacts().read([dir], userName: "Wren")[dir.path]
        #expect(fact?.firstSentence == nil && fact?.openTasksForYou == 0 && fact?.people.first == "Ines Berg")
    }

    @Test func aDamagedFileLeavesTheOthers() async throws {
        let dir = try folder("a", ["meta.json": "{", "summary.json": summary()])
        let fact = await MeetingListFacts().read([dir], userName: "Wren")[dir.path]
        #expect(fact?.people == [] && fact?.seriesKey == nil && fact?.firstSentence != nil)
        let empty = try folder("b", [:])
        #expect(await MeetingListFacts().read([empty], userName: "")[empty.path] == MeetingListFact())
    }

    @Test(arguments: [
        ("One.\\nTwo.", "One."), ("A line\\nand its rest. Two.", "A line and its rest."), ("Без точки", "Без точки"), ("  ", nil),
        ("Маяк зажигают в пятницу. Линза едет.", "Маяк зажигают в пятницу."), ("Version 3.1 ships. More.", "Version 3.1 ships."),
    ] as [(String, String?)])
    func firstSentence(text: String, sentence: String?) {
        #expect(MeetingListFacts.firstSentence(text.replacingOccurrences(of: "\\n", with: "\n")) == sentence)
    }
}
