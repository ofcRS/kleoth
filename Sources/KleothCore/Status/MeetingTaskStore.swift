import Foundation

/// Which of a meeting's tasks are ticked.
public enum MeetingTicks: Sendable, Equatable {
    /// The keys of the ticked tasks (``AfterMeetingReminders/itemKey(_:)``).
    case done(Set<String>)
    /// `tasks.json` is there and can't be read.
    case unreadable

    /// Nil when the ticks can't be read. The key is the text's: ask with the
    /// task as the summary has it, never with one cut to fit.
    public func isDone(_ item: ActionItem) -> Bool? {
        guard case .done(let keys) = self else { return nil }
        return keys.contains(AfterMeetingReminders.itemKey(item))
    }
}

/// Reads and writes a meeting's `tasks.json` (redesign §5.1): the key and the
/// date of every ticked task, never its text. One file at the folder's root for
/// all versions of the transcript. Only the app writes it. Every write holds
/// `.tasks.lock`, reads the file again, changes one task's entry, and never
/// goes through a link or over a file it can't read.
public struct MeetingTaskStore: Sendable {
    public static let fileName = "tasks.json", lockName = ".tasks.lock"

    public enum Failure: Error, Equatable {
        /// Something is at `tasks.json` that is not a list of ticks.
        case unreadable
    }

    private static let tasks = "tasks", version = "version"

    public init() {}

    /// No file: nothing is ticked.
    public func ticks(in dir: URL) -> MeetingTicks {
        guard let object = try? Self.object(in: dir) else { return .unreadable }
        return .done(Set(Self.entries(in: object).compactMap(Self.key)))
    }

    /// Unticking removes the entry, and the file when nothing else is in it.
    public func set(_ done: Bool, for item: ActionItem, at: Date, in dir: URL) throws {
        let key = AfterMeetingReminders.itemKey(item)
        // Nothing to untick: no lock file either.
        if !done, ticks(in: dir) == .done([]) { return }
        // History orders a meeting with no start time by its folder's date.
        let folderModified = (try? FileManager.default.attributesOfItem(atPath: dir.path))?[.modificationDate]
        defer {
            if let folderModified {
                try? FileManager.default.setAttributes([.modificationDate: folderModified], ofItemAtPath: dir.path)
            }
        }
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.lockName), wait: true)
        defer { lock?.release() }

        var object = try Self.object(in: dir)
        var entries = Self.entries(in: object)
        guard entries.contains(where: { Self.key($0) == key }) != done else { return }
        if done {
            entries.append(["key": key, "done_at": ISO8601DateFormatter().string(from: at)])
        } else {
            entries.removeAll { Self.key($0) == key }
        }
        object[Self.tasks] = entries.isEmpty ? nil : entries

        let url = dir.appendingPathComponent(Self.fileName)
        if object.keys.allSatisfy({ $0 == Self.version }) {
            try FileManager.default.removeItem(at: url)
            return
        }
        if object[Self.version] == nil { object[Self.version] = 1 }
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: url, options: .atomic)
    }

    // MARK: - Private

    /// The file's object, empty when nothing is there.
    private static func object(in dir: URL) throws -> [String: Any] {
        let url = dir.appendingPathComponent(fileName)
        var info = stat()
        if lstat(url.path, &info) != 0, errno == ENOENT { return [:] }
        guard let data = MeetingFiles.read(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object[tasks] == nil || object[tasks] is [Any] else { throw Failure.unreadable }
        return object
    }

    private static func entries(in object: [String: Any]) -> [Any] {
        object[tasks] as? [Any] ?? []
    }

    private static func key(_ entry: Any) -> String? {
        (entry as? [String: Any])?["key"] as? String
    }
}

extension MeetingLibrary {
    /// Which tasks of the meeting are ticked, for the CLI and the MCP tools.
    public func ticks(for listing: MeetingListing) -> MeetingTicks {
        MeetingTaskStore().ticks(in: listing.directory)
    }
}
