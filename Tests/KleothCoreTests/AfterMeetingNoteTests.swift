import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingNoteTests {
    typealias N = AfterMeetingNote
    let utc = TimeZone(identifier: "UTC")!

    func settings(folder: URL, pattern: String = AfterMeetingSettings.defaultFileName) -> AfterMeetingSettings {
        var settings = AfterMeetingSettings()
        settings.notesEnabled = true
        settings.notesFolder = folder.path
        settings.notesFileName = pattern
        return settings
    }

    @Test func theNoteHasFrontMatterTasksAndALinkBack() {
        let meeting = AfterMeetingFixture.meeting(title: "Invented \"Q1\" plan", participants: ["Alex Example", "Kim: Sample"])
        let note = N.render(meeting, includeTranscript: false)
        #expect(note.hasPrefix("""
        ---
        title: "Invented \\"Q1\\" plan"
        date: 2026-01-01
        started: 2026-01-01T10:00:00Z
        participants:
          - "Alex Example"
          - "Kim: Sample"
        tags:
          - kleoth
          - meeting
        kleoth_meeting: "meeting-2026-01-01-100000"
        ---

        # Invented "Q1" plan
        """))
        #expect(note.contains("## Action Items\n- [ ] "))
        #expect(note.contains("## TL;DR\nAn invented plan was agreed."))
        #expect(!note.contains("## Transcript"))
        #expect(note.hasSuffix("[Open in Kleoth](kleoth://meeting/meeting-2026-01-01-100000)\n"))
        #expect(N.render(meeting, includeTranscript: true).contains("## Transcript\n**Sam Invented** [0:00]: Hello there."))
        // A title can never break out of its YAML string.
        let hostile = AfterMeetingFixture.meeting(title: "a\"\nb: c\n---")
        #expect(N.render(hostile, includeTranscript: false).contains("title: \"a\\\" b: c ---\"\n"))
    }

    @Test func fileNamesStayInsideTheFolder() {
        func name(_ title: String, _ pattern: String = "{date} {title}") -> String {
            N.fileName(pattern: pattern, meeting: AfterMeetingFixture.meeting(title: title), timeZone: utc)
        }
        #expect(name("Invented planning") == "2026-01-01 Invented planning.md")
        #expect(name("../../etc/passwd") == "2026-01-01 ..-..-etc-passwd.md")
        #expect(name("a/b\\c:d") == "2026-01-01 a-b-c-d.md")
        #expect(name("Roadmap: Q1 / Q2", "{title}") == "Roadmap - Q1 - Q2.md")
        #expect(name("Sync #3 [draft] | x?", "{title}") == "Sync - 3 - draft - x.md")
        #expect(name("12:30 standup", "{title}") == "12-30 standup.md")
        #expect(name("..", "{title}") == "meeting-2026-01-01-100000.md")
        #expect(name(".hidden", "{title}") == "hidden.md")
        #expect(name("", "{title}") == "meeting-2026-01-01-100000.md")
        #expect(name("Line\none\ttab", "{title}") == "Line one tab.md")
        #expect(name("Notes.md", "{title}") == "Notes.md")
        #expect(name("x", "{date}-{time} {id}") == "2026-01-01-10-00 meeting-2026-01-01-100000.md")
        #expect(name("x", "sub/{title}") == "sub-x.md")
        let long = name(String(repeating: "é", count: 400), "{title}")
        #expect(long.count == N.nameLimit + 3)
        for title in ["../x", "/abs", "~/x", "a/../../b"] {
            #expect(!name(title).contains("/"))
        }
    }

    @Test func numberedNames() {
        #expect(N.numbered("Plan.md", 2) == "Plan (2).md")
        #expect(N.numbered("Plan (2).md", 3) == "Plan (3).md")
        #expect(N.numbered("Plan (draft).md", 2) == "Plan (draft) (2).md")
    }

    @Test func writesOnceRewritesItsOwnAndKeepsAnEditedNote() throws {
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        let meeting = AfterMeetingFixture.meeting()
        let first = N.write(meeting, settings: settings(folder: vault), previousFile: nil, previousHash: nil, timeZone: utc)
        #expect(first.outcome == .done("Wrote 2026-01-01 Invented planning.md"))
        let file = vault.appendingPathComponent("2026-01-01 Invented planning.md")
        #expect(first.noteFile == file.lastPathComponent)
        #expect(first.noteHash == N.sha256(try Data(contentsOf: file)))

        // Same content again: nothing to do. A new summary: rewritten in place, same name.
        let same = N.write(meeting, settings: settings(folder: vault), previousFile: first.noteFile, previousHash: first.noteHash, timeZone: utc)
        #expect(same.outcome == .done("Note up to date: 2026-01-01 Invented planning.md"))
        var changedSummary = AfterMeetingFixture.summary()
        changedSummary.tldr = "A different invented plan."
        let renamed = AfterMeetingFixture.meeting(title: "Renamed invented planning", summary: changedSummary)
        let rewrite = N.write(renamed, settings: settings(folder: vault), previousFile: first.noteFile, previousHash: first.noteHash, timeZone: utc)
        #expect(rewrite.outcome == .done("Updated 2026-01-01 Invented planning.md"))
        #expect(try String(contentsOf: file, encoding: .utf8).contains("A different invented plan."))

        // The user edits it: kept byte for byte, the note goes next to it.
        try Data("my own words\n".utf8).write(to: file)
        let edited = N.write(renamed, settings: settings(folder: vault), previousFile: rewrite.noteFile, previousHash: rewrite.noteHash, timeZone: utc)
        #expect(edited.outcome == .done("Your edited note was kept; wrote 2026-01-01 Invented planning (2).md"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "my own words\n")
        #expect(edited.noteFile == "2026-01-01 Invented planning (2).md")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: vault.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty)
    }

    @Test func aTakenNameIsNeverOverwritten() throws {
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        let taken = vault.appendingPathComponent("2026-01-01 Invented planning.md")
        try Data("someone else's note\n".utf8).write(to: taken)
        // A link where the second name would go is not followed either.
        let outside = vault.appendingPathComponent("outside.txt")
        try Data("outside\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("2026-01-01 Invented planning (2).md"),
                                                   withDestinationURL: outside)
        let result = N.write(AfterMeetingFixture.meeting(), settings: settings(folder: vault), previousFile: nil, previousHash: nil, timeZone: utc)
        #expect(result.outcome == .done("Wrote 2026-01-01 Invented planning (3).md"))
        #expect(try String(contentsOf: taken, encoding: .utf8) == "someone else's note\n")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside\n")
    }

    @Test func aMissingFolderIsTriedAgainAndNoFolderFails() {
        var unset = AfterMeetingSettings()
        unset.notesFolder = ""
        guard case .permanent = N.write(AfterMeetingFixture.meeting(), settings: unset, previousFile: nil, previousHash: nil).outcome
        else { Issue.record("expected permanent"); return }
        let gone = N.write(AfterMeetingFixture.meeting(),
                           settings: settings(folder: URL(fileURLWithPath: "/Volumes/Invented Vault \(UUID().uuidString)")),
                           previousFile: nil, previousHash: nil)
        guard case .transient(let line, _) = gone.outcome else { Issue.record("\(gone.outcome)"); return }
        #expect(line.hasPrefix("The notes folder isn't there"))
    }

    @Test func aRecordedNameThatIsNotPlainIsIgnored() throws {
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        // A tampered actions.json cannot steer the write outside the folder.
        let result = N.write(AfterMeetingFixture.meeting(), settings: settings(folder: vault),
                             previousFile: "../escape.md", previousHash: "00", timeZone: utc)
        #expect(result.noteFile == "2026-01-01 Invented planning.md")
        #expect(!FileManager.default.fileExists(atPath: vault.deletingLastPathComponent().appendingPathComponent("escape.md").path))
    }
}
