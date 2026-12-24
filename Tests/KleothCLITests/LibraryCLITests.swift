import Testing
import Foundation
import KleothCore
@testable import kleoth

/// `kleoth list`, `show`, `search` and `mcp`: what each command line parses
/// to and which folder it reads. No real meetings are read.
@Suite struct LibraryCLITests {
    @Test func dirOptionWinsAndExpandsTilde() throws {
        let list = try List.parse(["--dir", "~/Somewhere/Kleoth", "--json"])
        #expect(list.library.root.path == NSHomeDirectory() + "/Somewhere/Kleoth")
        #expect(list.json)
        // Without --dir: Settings' folder (config.json's output_dir, else ~/Kleoth).
        #expect(try List.parse([]).library.root == Settings.load().outputDir)
    }

    @Test func listFiltersParse() throws {
        let list = try List.parse(["--since", "2026-01-01", "--until", "2026-01-31", "--participant", "alice", "--text", "sync", "--limit", "5"])
        let filter = try list.dates.filter(titleText: list.text)
        #expect(filter.since == MeetingFilter.parseBound("2026-01-01", endOfDay: false))
        #expect(filter.until == MeetingFilter.parseBound("2026-01-31", endOfDay: true))
        #expect(filter.participant == "alice")
        #expect(filter.titleText == "sync")
        #expect(list.limit == 5)
        #expect(throws: Error.self) { try List.parse(["--since", "last week"]).dates.filter() }
    }

    @Test func showAndSearchParse() throws {
        let show = try Show.parse(["2026-12-04", "--transcript", "--from", "60", "--to", "120"])
        #expect(show.meeting == "2026-12-04")
        #expect(show.transcript && !show.meta)
        #expect(show.from == 60 && show.to == 120)

        let search = try Search.parse(["budget", "\"next week\"", "--limit", "3", "--hits", "1", "--json"])
        #expect(search.query == ["budget", "\"next week\""])
        #expect(search.limit == 3 && search.hits == 1 && search.json)
        #expect(throws: Error.self) { try Search.parse(["x", "--limit", "0"]) }
        #expect(throws: Error.self) { try Search.parse([]) }
    }

    @Test func mcpTakesOnlyTheFolder() throws {
        let mcp = try MCP.parse(["--dir", "/tmp/Kleoth"])
        #expect(mcp.library.root.path == "/tmp/Kleoth")
        #expect(throws: Error.self) { try MCP.parse(["--json"]) }
        #expect(Kleoth.configuration.subcommands.contains { $0 == MCP.self })
    }

    @Test func versionOutsideTheAppIsDev() {
        // The test runner is not Kleoth.app/Contents/Helpers/kleoth.
        #expect(KleothVersion.current == "dev")
    }

    // MARK: Ticks: what `kleoth show` prints, from the built tool

    private final class Marker {}

    private func show(_ dir: URL, _ arguments: String...) throws -> (out: String, err: String) {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("kleoth")
        process.arguments = ["show", dir.lastPathComponent, "--dir", dir.deletingLastPathComponent().path] + arguments
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let texts = [out, err].map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return (texts[0], texts[1])
    }

    @Test func showSaysWhichTasksAreDone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-show-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("meeting-2026-01-05-100000", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let summary = #"{"tldr":"The lamp is late.","overview":"","per_speaker_highlights":[],"action_items":[{"owner":"Wren","task":"Send the draft to Ines","due":"Friday"},{"owner":"Tomas","task":"Order the lamp glass"}]}"#
        try Data(summary.utf8).write(to: dir.appendingPathComponent("summary.json"))
        try Data(#"{"title":"Harbour call","date":"2026-01-05","participants":[]}"#.utf8).write(to: dir.appendingPathComponent("meta.json"))
        try MeetingTaskStore().set(true, for: ActionItem(owner: "Wren", task: "Send the draft to Ines"), at: .now, in: dir)

        let text = try show(dir)
        #expect(text.out.contains("\n- [x] Wren: Send the draft to Ines (due Friday)\n- [ ] Tomas: Order the lamp glass\n"))
        #expect(text.err.isEmpty)
        func done(_ out: String) throws -> [JSONValue?]? {
            try JSONValue.parse(Data(out.utf8))["summary"]?["action_items"]?.arrayValue?.map { $0["done"] }
        }
        #expect(try done(show(dir, "--json").out) == [true, false])

        try Data("not json".utf8).write(to: dir.appendingPathComponent("tasks.json"))
        let unreadable = try show(dir)
        #expect(unreadable.out.contains("\n- Wren: Send the draft to Ines (due Friday)\n- Tomas: Order the lamp glass\n"))
        #expect(unreadable.err == "Ticks can't be read (tasks.json).\n")
        #expect(try done(show(dir, "--json").out) == [.null, .null])
    }
}
