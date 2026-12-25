import Testing
@testable import KleothCore

@Suite struct WindowTextTests {
    @Test func transcribeAll() {
        #expect(WindowText.transcribeAll(48) == "Transcribe All 48 On-device")
        #expect(WindowText.transcribeAll(1) == "Transcribe On-device")
        #expect(WindowText.transcribe(2, of: 3) == "Transcribe 2 On-device")
        #expect(WindowText.transcribe(3, of: 3) == "Transcribe On-device")
        #expect(WindowText.transcribeQuestion(48) == "Transcribe 48 meetings on this Mac?")
        #expect(WindowText.transcribeQuestion(1) == "Transcribe this meeting on this Mac?")
    }

    @Test func theQuestionSaysWhoGetsWhatAndWhatIsBilled() {
        let lines = ["The transcript, title and people's names go to Codex.", "Then runs: Cover by OpenRouter."]
        #expect(WindowText.transcribeMessage(lines, count: 2, runs: [.cover(.openRouter)])
            == "One after another. For each:\n\(lines[0])\n\(lines[1])\nEach cover is billed to your OpenRouter account.")
        #expect(WindowText.transcribeMessage(lines, count: 1, runs: [.cover(.openRouter)])
            == "\(lines[0])\n\(lines[1])\nThe cover is billed to your OpenRouter account.")
        for free in [[AfterSummaryStep.cover(.codex)], [.action(.webhook)], []] {
            #expect(!WindowText.transcribeMessage(lines, count: 2, runs: free).contains("billed"))
        }
    }

    @Test func runsOfSeveral() {
        #expect(WindowText.runs([[.action(.notes)], [.cover(.codex), .action(.notes), .action(.webhook)], []])
            == [.cover(.codex), .action(.notes), .action(.webhook)])
    }

    @Test func whatASearchDidNotFind() {
        for text in [WindowText.noMeetingFound("pier"), WindowText.noScreenRecordingFound("pier"), WindowText.noDictationFound("pier")] {
            #expect(text.hasPrefix("No ") && text.contains("“pier”") && text.hasSuffix("."))
        }
    }

    @Test func counts() {
        #expect(WindowText.several(3) == "3 meetings")
        #expect(WindowText.deleteDictations(1) == "Delete this dictation?" && WindowText.deleteDictations(4) == "Delete 4 dictations?")
    }

    @Test func tryAgainOnDeviceSaysTheDownload() {
        #expect(WindowText.tryAgainOnDevice.contains("600 MB") && WindowText.tryAgainOnDevice.contains("stays on this Mac"))
        #expect(WindowText.tryAgainOnDevice.split(separator: " ").count <= 14)
    }
}
