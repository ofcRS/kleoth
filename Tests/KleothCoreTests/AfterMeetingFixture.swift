import Foundation
@testable import KleothCore

/// Invented meetings for the after-meeting tests: in memory, or written into
/// a `LibraryFixture` the way Kleoth writes them.
enum AfterMeetingFixture {
    static let start = Date(timeIntervalSince1970: 1_767_261_600)    // 2026-01-01 10:00 UTC

    static func summary(
        items: [ActionItem] = [
            ActionItem(owner: "You", task: "Send the invented agenda", due: "2026-01-09"),
            ActionItem(owner: "Alex Example", task: "Book the sample room"),
            ActionItem(owner: "unassigned", task: "Decide on the made-up launch date"),
        ]
    ) -> MeetingSummary {
        MeetingSummary(
            title: "Invented planning", tldr: "An invented plan was agreed.", overview: "Nothing here is real.",
            actionItems: items,
            perSpeakerHighlights: [SpeakerHighlight(speaker: "You", highlights: ["Will send the agenda."])]
        )
    }

    static func meeting(
        directory: URL = URL(fileURLWithPath: "/tmp/kleoth-invented/meeting-2026-01-01-100000"),
        title: String = "Invented planning",
        summary: MeetingSummary = summary(),
        participants: [String] = ["Alex Example"],
        speakerNames: [String: String] = ["speaker_0": "Sam Invented", "speaker_1": "Alex Example"],
        transcript: Transcript? = Transcript(utterances: [
            Utterance(speakerId: "speaker_0", speakerName: "Sam Invented", start: 0, end: 2, text: "Hello there."),
            Utterance(speakerId: "speaker_1", speakerName: "Alex Example", start: 2, end: 4, text: "Hi."),
        ])
    ) -> AfterMeetingMeeting {
        AfterMeetingMeeting(
            directory: directory, id: directory.lastPathComponent, title: title, date: "2026-01-01",
            startedAt: start, startedAtText: "2026-01-01T10:00:00Z", participants: participants,
            languageCode: "en", transcriptTier: transcript == nil ? nil : TranscriptTier.sotaScribe,
            durationSeconds: 1_234.56, summary: summary, transcript: transcript,
            metadata: MeetingMetadata(title: title, date: "2026-01-01", startedAt: "2026-01-01T10:00:00Z",
                                      participants: participants),
            speakerNames: speakerNames
        )
    }

    /// A summarized meeting folder (meta, summary, transcript, speakers).
    @discardableResult
    static func folder(in library: LibraryFixture, name: String = "meeting-2026-01-01-100000",
                       title: String = "Invented planning") throws -> URL {
        try library.meeting(
            name, title: title, startedAt: "2026-01-01T10:00:00Z", participants: ["Alex Example"],
            duration: nil,    // the library fixture's cost block is not the one Kleoth writes
            summary: LibraryFixture.summary(
                tldr: "An invented plan was agreed.", overview: "Nothing here is real.",
                actionItems: [("You", "Send the invented agenda", "2026-01-09"), ("Alex Example", "Book the sample room", nil)]),
            turns: [.init(speaker: "speaker_0", start: 0, text: "Hello there"), .init(speaker: "speaker_1", start: 2, text: "Hi")],
            speakers: ["speaker_0": "Sam Invented", "speaker_1": "Alex Example"])
    }

    static func temporaryFolder(_ label: String = "after-meeting") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A Reminders backend that keeps everything in memory.
final class FakeRemindersBackend: RemindersBackend, @unchecked Sendable {
    private let lock = NSLock()
    var access = true
    var lists: [String: String] = [:]        // id → title
    var failCreateAfter: Int?                // fail every create after this many
    var listError: RemindersBackendError?
    private(set) var created: [(draft: ReminderDraft, list: String)] = []
    private(set) var resolveCalls = 0

    func hasAccess() async -> Bool { lock.withLock { access } }

    func resolveList(identifier: String?, defaultTitle: String) async throws -> (id: String, title: String) {
        try lock.withLock {
            resolveCalls += 1
            if let listError { throw listError }
            if let identifier {
                guard let title = lists[identifier] else { throw RemindersBackendError.listMissing }
                return (identifier, title)
            }
            if let found = lists.first(where: { $0.value == defaultTitle }) { return (found.key, found.value) }
            let id = "list-\(lists.count + 1)"
            lists[id] = defaultTitle
            return (id, defaultTitle)
        }
    }

    func create(_ draft: ReminderDraft, inList listId: String) async throws -> String {
        try lock.withLock {
            if let limit = failCreateAfter, created.count >= limit {
                throw RemindersBackendError.saveFailed("invented failure")
            }
            created.append((draft, listId))
            return "reminder-\(created.count)"
        }
    }

    /// Like EventKit's search: the list's reminders whose notes carry `link`.
    func remindersMade(inList listId: String, link: String) async -> [String: String] {
        lock.withLock {
            var found: [String: String] = [:]
            for (index, item) in created.enumerated() where item.list == listId && item.draft.notes.contains(link) {
                found[item.draft.title] = "reminder-\(index + 1)"
            }
            return found
        }
    }
}
