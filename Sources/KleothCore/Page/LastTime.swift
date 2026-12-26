import Foundation

/// The meeting before this one, for the call's page: only one that everyone who is invited now was in (`EarlierMeetings`). Stays on this Mac.
public struct LastTime: Sendable, Equatable {
    public var date: Date
    public var summary: String
    /// Those not ticked; all of them when the ticks can't be read.
    public var openTasks: [String]

    public init(date: Date, summary: String, openTasks: [String]) {
        self.date = date
        self.summary = summary
        self.openTasks = openTasks
    }

    /// Reads the meetings' folders: never on the main thread.
    public static func find(for call: LiveCall, in outputDir: URL) -> LastTime? {
        guard let event = call.event else { return nil }
        var context = MeetingContext()
        context.fill(from: event)
        let metadata = MeetingMetadata(title: event.title, date: ContextMeetingScan.day(call.since),
                                       startedAt: ISO8601DateFormatter().string(from: call.since), participants: event.participants,
                                       consentAcknowledged: true, context: context)
        let current = ContextMeeting(folder: call.folder, metadata: metadata, hasSummary: false)
        guard let earlier = EarlierMeetings.pick(for: current, among: ContextMeetingScan.scan(outputDir: outputDir), limit: 1).first?.meeting,
              let date = earlier.startedAt,
              let summary = MeetingFiles.read(earlier.folder.appendingPathComponent("summary.json"))
                .flatMap({ try? MeetingStore.makeDecoder().decode(MeetingSummary.self, from: $0) }) else { return nil }
        let ticks = MeetingTaskStore().ticks(in: earlier.folder)
        return LastTime(date: date, summary: summary.tldr.trimmingCharacters(in: .whitespacesAndNewlines),
                        openTasks: MeetingPageFacts.tasks(summary.actionItems).filter { ticks.isDone($0) != true }.map(MeetingPageFacts.task))
    }
}
