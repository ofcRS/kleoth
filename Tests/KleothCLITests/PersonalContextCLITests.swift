import Testing
import Foundation
import KleothCore
@testable import kleoth

/// What `kleoth summarize` sends as personal context (design 2026-12-06):
/// only with `personal_context` on, never with `--no-context`. A temporary
/// output folder with an invented profile; no network, no key.
@Suite struct PersonalContextCLITests {
    private func outputFolder() throws -> (url: URL, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-cli-context-\(UUID().uuidString)", isDirectory: true)
        let files = PersonalContextFiles(outputDir: dir)
        try files.createProfileIfMissing()
        try Data("I lead the billing team at Example Co.\n".utf8).write(to: files.profileURL)
        return (dir, { try? FileManager.default.removeItem(at: dir) })
    }

    private let metadata = MeetingMetadata(title: "Weekly sync", date: "2026-11-27")

    private func settings(on: Bool, outputDir: URL) -> Settings {
        Settings(outputDir: outputDir, defaultModel: ModelCatalog.defaultModel, personalContext: on)
    }

    @Test func summarizeSendsTheProfileWithTheSwitchOn() throws {
        let (dir, cleanup) = try outputFolder()
        defer { cleanup() }
        let block = try Summarize.parse(["meeting.m4a"])
            .personalContext(settings: settings(on: true, outputDir: dir), outputDir: dir, meetingDir: nil, metadata: metadata)
        #expect(try #require(block).text.contains("| I lead the billing team at Example Co."))
    }

    @Test func noContextSendsNone() throws {
        let (dir, cleanup) = try outputFolder()
        defer { cleanup() }
        let block = try Summarize.parse(["meeting.m4a", "--no-context"])
            .personalContext(settings: settings(on: true, outputDir: dir), outputDir: dir, meetingDir: nil, metadata: metadata)
        #expect(block == nil)
    }

    @Test func theSwitchOffSendsNone() throws {
        let (dir, cleanup) = try outputFolder()
        defer { cleanup() }
        let block = try Summarize.parse(["meeting.m4a"])
            .personalContext(settings: settings(on: false, outputDir: dir), outputDir: dir, meetingDir: nil, metadata: metadata)
        #expect(block == nil)
    }

    @Test func thePreviewReadsTheMeetingsFolder() throws {
        let (dir, cleanup) = try outputFolder()
        defer { cleanup() }
        let meeting = dir.appendingPathComponent("meeting-2026-11-27-100000", isDirectory: true)
        try FileManager.default.createDirectory(at: meeting, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try encoder.encode(metadata).write(to: meeting.appendingPathComponent("meta.json"))

        let (title, block) = try ContextCommand.Preview.parse([meeting.path])
            .preview(settings: settings(on: false, outputDir: dir))
        #expect(title == "Weekly sync")
        #expect(try #require(block).text.contains("Quote code: \(PersonalContext.previewCode)."))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("context/people").path), "A preview writes nothing.")
    }
}
