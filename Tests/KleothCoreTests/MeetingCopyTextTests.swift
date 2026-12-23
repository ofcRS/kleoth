import Foundation
import Testing
@testable import KleothCore

@Suite struct MeetingCopyTextTests {
    @Test func copyTasks() {
        let draft = ActionItem(owner: "Wren", task: "Send the draft to Ines", due: "Friday")
        let tasks = [draft, ActionItem(owner: "unassigned", task: "Order the\nlamp glass", due: "null"),
                     ActionItem(owner: "Tomas", task: " "), ActionItem(owner: "Tomas", task: "Check the crane")]
        let me: Set<String> = ["you", "me", "wren"]
        #expect(MeetingCopyText.tasks(tasks, userNames: me) { $0.task == draft.task } == """
            - [x] Send the draft to Ines (You, Friday)
            - [ ] Order the lamp glass (No owner)
            - [ ] Check the crane (Tomas)
            """)
        #expect(MeetingCopyText.tasks([draft], userNames: me) { _ in nil } == "- Send the draft to Ines (You, Friday)")
        #expect(MeetingCopyText.tasks([], userNames: me) { _ in true } == "")
    }

    @Test func copyTranscript() {
        let transcript = Transcript(utterances: [
            Utterance(speakerId: "speaker_1", speakerName: "Ines", start: 4.7, text: "Good morning."),
            Utterance(speakerId: "speaker_2", text: "The lamp\nis late. "),
            Utterance(speakerId: "speaker_1", speakerName: "Ines", start: 9, text: "  "),
            Utterance(speakerId: "speaker_0", speakerName: "You", start: 3_725, text: "On Friday."),
        ])
        #expect(MeetingCopyText.transcript(transcript) == """
            [0:04] Ines: Good morning.
            Speaker 3: The lamp is late.
            [1:02:05] You: On Friday.
            """)
    }
}
