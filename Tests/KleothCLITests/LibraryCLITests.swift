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
}
