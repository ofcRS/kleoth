import Foundation

/// What a row shows besides the title, the time and the state.
public struct MeetingListFact: Sendable, Equatable {
    /// Without the user.
    public var people: [String]
    /// Of the summary.
    public var firstSentence: String?
    /// Yours by name. Those of nobody don't count.
    public var openTasksForYou: Int
    /// `calendar_series_key`.
    public var seriesKey: String?

    public init(people: [String] = [], firstSentence: String? = nil, openTasksForYou: Int = 0, seriesKey: String? = nil) {
        self.people = people
        self.firstSentence = firstSentence
        self.openTasksForYou = openTasksForYou
        self.seriesKey = seriesKey
    }
}

/// Reads them from the meetings' folders, off the main thread, and keeps them in memory: a folder whose four files have the
/// same size and date is not read again. Never goes through a link.
public actor MeetingListFacts {
    private static let files = ["meta.json", "speakers.json", "summary.json", MeetingTaskStore.fileName]

    private var known: [String: (stamp: String, fact: MeetingListFact)] = [:]
    /// Folders read, for the tests.
    private(set) var filesRead = 0

    public init() {}

    /// By folder path.
    public func read(_ folders: [URL], userName: String) -> [String: MeetingListFact] {
        var facts: [String: MeetingListFact] = [:]
        for dir in folders {
            let stamp = ([userName] + Self.files.map { MeetingFiles.regularFile(dir.appendingPathComponent($0))?.stamp ?? "-" }).joined(separator: "|")
            if let hit = known[dir.path], hit.stamp == stamp {
                facts[dir.path] = hit.fact
            } else {
                let fact = Self.fact(of: dir, userName: userName)
                filesRead += 1
                known[dir.path] = (stamp, fact)
                facts[dir.path] = fact
            }
        }
        return facts
    }

    /// Keeps only what is still listed.
    public func forget(allBut folders: Set<String>) { known = known.filter { folders.contains($0.key) } }

    static func fact(of dir: URL, userName: String) -> MeetingListFact {
        func decoded<Value: Decodable>(_ name: String, _ type: Value.Type) -> Value? {
            MeetingFiles.read(dir.appendingPathComponent(name)).flatMap { try? MeetingStore.makeDecoder().decode(type, from: $0) }
        }
        let metadata = decoded("meta.json", MeetingMetadata.self), summary = decoded("summary.json", MeetingSummary.self)
        let speakerNames = decoded("speakers.json", SpeakerMap.self)?.names ?? [:]
        let userNames = AfterMeetingReminders.userNames(speakerNames: speakerNames, userName: userName)
        let ticks = summary.map { $0.actionItems.isEmpty ? .done([]) : MeetingTaskStore().ticks(in: dir) } ?? .done([])
        let tasks = MeetingPageFacts.tasks(summary?.actionItems ?? []).filter {
            MeetingPageFacts.owner($0.owner, userNames: userNames) == .you && ticks.isDone($0) != true
        }
        return MeetingListFact(
            people: MeetingPageFacts.names(metadata, speakerNames: speakerNames, userNames: userNames).names,
            firstSentence: firstSentence(summary?.tldr ?? ""), openTasksForYou: tasks.count, seriesKey: metadata?.context?.calendarSeriesKey)
    }

    /// Line breaks inside it become spaces. Nil when there is nothing.
    static func firstSentence(_ text: String) -> String? {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var sentence: String?
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences]) { part, _, _, stop in
            sentence = part
            stop = true
        }
        let words = (sentence ?? text).trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }
}
