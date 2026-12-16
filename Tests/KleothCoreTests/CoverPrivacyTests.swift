import Foundation
import Testing
@testable import KleothCore

/// What the owner wrote about a cover, and what the cover shows, go nowhere
/// but the scene step (covers looks and rating design §5): not to an AI app
/// over MCP, not into search, not into an after-meeting action.
@Suite struct CoverPrivacyTests {
    /// Every word only the cover's two files hold.
    private static let markers = ["zebrafish", "quokka", "marzipan", "xylophone"]

    private func meeting(in fixture: LibraryFixture) throws -> URL {
        let dir = try AfterMeetingFixture.folder(in: fixture)
        var record = CoverRecord(
            state: .drawn, style: CoverStyle.oneSet.rawValue, scene: "A zebrafish on a pier.",
            createdAt: "2026-12-16T10:15:00Z", hero: "a zebrafish", look: "xylophone colours")
        record.topics = [CoverTopic(topic: "the pier", icon: "a zebrafish")]
        try CoverStore().writeRecord(record, in: dir)
        var rating = CoverRating(of: record)
        rating.stars = 2
        rating.liked = "the quokka"
        rating.disliked = "too much marzipan"
        rating.ratedAt = "2026-12-16T10:20:00Z"
        try CoverFeedbackStore().save(rating, in: dir)
        // The files do hold them, or the checks below prove nothing.
        let written = try ["cover.json", "cover-feedback.json"]
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        for marker in Self.markers { #expect(written.contains(marker)) }
        return dir
    }

    private func expectClean(_ text: String, _ place: String) {
        #expect(!text.isEmpty, "\(place)")
        for marker in Self.markers { #expect(!text.contains(marker), "\(place): \(marker)") }
    }

    @Test func noToolForAnAIAppReturnsThem() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let dir = try meeting(in: fixture)
        let server = MeetingsMCP.server(library: fixture.library, index: fixture.index(), version: "9.9.9")
        func call(_ tool: String, _ arguments: [String: JSONValue]) throws -> String {
            let message: JSONValue = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": [
                    "_meta": [
                        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                        "io.modelcontextprotocol/clientInfo": ["name": "test", "version": "0"],
                        "io.modelcontextprotocol/clientCapabilities": [:],
                    ],
                    "name": .string(tool), "arguments": .object(arguments),
                ],
            ]
            let result = try #require(server.handle(message: message)?["result"])
            #expect(result["isError"]?.boolValue != true, "\(tool)")
            return try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        }
        let id = JSONValue.string(dir.lastPathComponent)
        expectClean(try call("get_meeting", ["meeting": id]), "get_meeting")
        expectClean(try call("get_transcript", ["meeting": id]), "get_transcript")
        expectClean(try call("list_meetings", [:]), "list_meetings")
        expectClean(try call("list_action_items", [:]), "list_action_items")
        for marker in Self.markers {
            let found = try JSONValue.parse(Data(call("search_meetings", ["query": .string(marker)]).utf8))
            #expect(found["matching_meetings"]?.intValue == 0, "\(marker)")
        }
        // Nor the cache files search keeps.
        let cached = try #require(FileManager.default.enumerator(at: fixture.cache, includingPropertiesForKeys: nil))
        for case let url as URL in cached where url.pathExtension == "idx" {
            expectClean(String(decoding: try Data(contentsOf: url), as: UTF8.self), url.lastPathComponent)
        }
    }

    @Test func noAfterMeetingActionSendsThem() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let meeting = try AfterMeetingMeeting.load(from: self.meeting(in: fixture))
        expectClean(AfterMeetingNote.render(meeting, includeTranscript: true), "note")
        expectClean(
            String(decoding: try AfterMeetingWebhook.body(meeting, includeTranscript: true, deliveryId: "d"), as: UTF8.self),
            "webhook")
        expectClean(AfterMeetingAgent.message(meeting: meeting, instructions: "").text, "agent")
        let prompt = try AfterMeetingPrompt.messages(prompt: "Write a note.", meeting: meeting, budget: 100_000, code: "abc123")
        expectClean(String(describing: prompt), "prompt")
        expectClean(
            AfterMeetingCommand.environment(for: meeting, attempt: 1, isTest: false, inherited: [:])
                .map { "\($0.key)=\($0.value)" }.joined(separator: "\n"),
            "command")
    }
}
