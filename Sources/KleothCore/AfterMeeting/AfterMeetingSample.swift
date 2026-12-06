import Foundation

/// The invented meeting Settings' Test (and `kleoth actions test`) runs a
/// command on (design §5): a real meeting folder's files, invented content.
public enum AfterMeetingSample {
    public static let title = "Sample meeting (Kleoth test)"
    public static let folderName = "meeting-2026-01-15-100000"

    /// Writes the sample meeting into a new folder inside `parent` and returns it.
    public static func write(in parent: URL) throws -> URL {
        let dir = parent.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines: [(speaker: String, start: Double, text: String)] = [
            ("speaker_0", 0, "Thanks for joining. This is an invented meeting for testing."),
            ("speaker_1", 4.5, "Happy to. Let's check the plan for the sample launch."),
            ("speaker_0", 9.0, "I'll send the draft agenda by Friday."),
            ("speaker_1", 12.5, "And I'll book the room for the demo."),
            ("speaker_0", 16.0, "Great. Anything else?"),
            ("speaker_1", 18.0, "No, that's all for today."),
        ]
        let words = lines.map { ScribeWord(text: $0.text, start: $0.start, end: $0.start + 3, type: "word", speakerId: $0.speaker) }
        let raw = ScribeResponse(text: lines.map(\.text).joined(separator: " "), words: words,
                                 audioDurationSecs: 21, languageCode: "en")
        let speakers = SpeakerMap(names: ["speaker_0": "You", "speaker_1": "Alex Example"])
        let transcript = SpeakerMapper.apply(speakers, to: TranscriptNormalizer.normalize(raw, tier: TranscriptTier.sotaScribe))
        let summary = MeetingSummary(
            title: title,
            tldr: "An invented meeting to test Kleoth's after-meeting command. Two action items were agreed.",
            overview: "You and Alex Example checked the plan for an invented launch. Nothing here is real.",
            actionItems: [
                ActionItem(owner: "You", task: "Send the draft agenda", due: "2026-01-16"),
                ActionItem(owner: "Alex Example", task: "Book the room for the demo"),
            ],
            perSpeakerHighlights: [
                SpeakerHighlight(speaker: "You", highlights: ["Will send the draft agenda by Friday."]),
                SpeakerHighlight(speaker: "Alex Example", highlights: ["Will book the room."]),
            ]
        )
        let metadata = MeetingMetadata(
            title: title, date: "2026-01-15", startedAt: "2026-01-15T10:00:00Z",
            participants: ["Alex Example"], consentAcknowledged: true, languageCode: "en",
            transcriptTier: TranscriptTier.sotaScribe
        )
        let markdown = MarkdownRenderer.render(summary: summary, transcript: transcript, metadata: metadata, includeTranscript: true)
        try MeetingStore(baseDir: parent).save(
            in: dir, raw: raw, transcript: transcript, summary: summary, summaryMarkdown: markdown,
            speakerMap: speakers, metadata: metadata)
        return dir
    }

    /// The prefix of every sample folder in the temporary folder.
    public static let folderPrefix = "kleoth-after-meeting-test-"

    /// A new place for one Test's sample meeting (not made yet).
    public static func newParent() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(folderPrefix)\(UUID().uuidString)", isDirectory: true)
    }

    /// Runs `settings`' command once on a fresh sample meeting in `parent`
    /// with `KLEOTH_TEST=1`, then deletes `parent`. The program runs for
    /// real. An app that quits mid-Test deletes `parent` itself.
    public static func testCommand(
        settings: AfterMeetingSettings, parent: URL = newParent(), runner: any ProcessRunner = AfterMeetingCommand.runner,
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) async -> AfterMeetingOutcome {
        defer { try? FileManager.default.removeItem(at: parent) }
        do {
            let dir = try write(in: parent)
            let meeting = try AfterMeetingMeeting.load(from: dir)
            return await AfterMeetingCommand.run(
                settings.commandPath, on: meeting, timeoutSeconds: settings.commandTimeoutSeconds,
                attempt: 1, isTest: true, runner: runner, inherited: inherited)
        } catch {
            return .permanent("Couldn't make the sample meeting: \(error.localizedDescription)")
        }
    }

    /// Deletes sample folders a quit or a crash left in the temporary folder.
    public static func removeLeftovers(in folder: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
