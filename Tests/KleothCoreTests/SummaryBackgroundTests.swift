import CryptoKit
import Foundation
import Testing
@testable import KleothCore

/// Personal context in the summary request (design §2.3): with the feature
/// off, or nothing to send, the request is byte-identical to the one before
/// it; with a block, only the user message changes, and the block sits
/// between the header lines and the transcript. Invented meeting only.
@Suite struct SummaryBackgroundTests {
    private func firstRequest(background: String?, spellings: [String] = []) async throws -> [ChatMessage] {
        let client = MockChatClient(results: [.success(ChatCompletion(content: MeetingVocabularyTests.completeAnswer, finishReason: "stop"))])
        var summarizer = Summarizer(client: client)
        summarizer.preferredSpellings = spellings
        summarizer.background = background
        _ = try await summarizer.summarize(transcript: MeetingVocabularyTests.transcript(), metadata: MeetingVocabularyTests.metadata())
        return try #require(client.calls.first).messages
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The cached prefix: these two never change with personal context, and
    /// only on purpose otherwise (the dictation prompt's idiom).
    @Test func theSystemPromptAndSchemaArePinned() {
        #expect(Self.sha256(Summarizer.systemPrompt) == "ce03466e719d45e5a8ab42d2e98fc64e8cbf0c133f5de84fd1aaf3adb5c2cc16")
        #expect(Self.sha256(Summarizer.schemaJSON) == "f8a4606b6e71f93c395d1860f5aa347ae673d93269ea6dd51d27d935fc3486fd")
    }

    @Test func noBackgroundLeavesTheRequestByteIdentical() async throws {
        for background in [nil, "", "  \n "] as [String?] {
            let messages = try await firstRequest(background: background)
            #expect(messages.count == 2)
            #expect(messages[0].content == Summarizer.systemPrompt)
            #expect(messages[1].content == MeetingVocabularyTests.userContentWithoutSpellings)
        }
    }

    @Test func aBackgroundGoesBetweenTheHeaderAndTheTranscript() async throws {
        let block = "BACKGROUND FOR THIS SUMMARY, from Kleoth.\n<<<KLEOTH PROFILE c0de\n| I run the billing team.\nKLEOTH PROFILE c0de>>>"
        let plain = try await firstRequest(background: nil)
        let messages = try await firstRequest(background: block)
        #expect(messages[0].content == plain[0].content, "The system prompt is untouched.")
        #expect(messages[1].content == """
        Meeting: Launch
        Date: 2026-05-30
        Participants: Alice, Bob
        Transcript language: English. Write the entire summary in English.

        \(block)

        Transcript:
        Alice: Acme flow ships Monday.
        Bob: Zor blat too.
        """)
    }

    @Test func spellingsStayInTheHeaderAboveTheBackground() async throws {
        let messages = try await firstRequest(background: "BACKGROUND", spellings: ["Acmeflow"])
        let content = messages[1].content
        let spellings = try #require(content.range(of: "Preferred spellings: [\"Acmeflow\"]"))
        let background = try #require(content.range(of: "\n\nBACKGROUND\n\nTranscript:\n"))
        #expect(spellings.upperBound < background.lowerBound)
    }

    @Test func aRetryCarriesTheSameBackground() async throws {
        // A first answer missing its TL;DR, then a complete one: the retry is the same request plus a repair turn.
        let incomplete = #"{"title":"Launch","overview":"","action_items":[],"per_speaker_highlights":[]}"#
        let client = MockChatClient(results: [
            .success(ChatCompletion(content: incomplete, finishReason: "stop")),
            .success(ChatCompletion(content: MeetingVocabularyTests.completeAnswer, finishReason: "stop")),
        ])
        var summarizer = Summarizer(client: client)
        summarizer.background = "BACKGROUND"
        _ = try await summarizer.summarize(transcript: MeetingVocabularyTests.transcript(), metadata: MeetingVocabularyTests.metadata())
        #expect(client.calls.count == 2)
        #expect(client.calls.allSatisfy { $0.messages[1].content.contains("\n\nBACKGROUND\n\nTranscript:\n") })
    }
}
