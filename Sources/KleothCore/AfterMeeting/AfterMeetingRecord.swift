import Foundation

/// One action's outcome in one meeting (design §3): a round's state, attempts,
/// times and error line, plus the action's own idempotency data. Never
/// summary or transcript text. Stored under `actions.<action>` in the
/// meeting's `actions.json`, snake_case, ISO 8601 dates.
public struct AfterMeetingEntry: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// Queued, running, or waiting for a retry (`nextAttemptAt`).
        case pending
        case done
        case failed
    }

    public enum Trigger: String, Codable, Sendable {
        /// A summary was written and this action had never run here.
        case automatic
        /// Run again / Run on the meeting page, or `kleoth actions run`.
        case byHand = "by_hand"
    }

    public var state: State
    public var trigger: Trigger
    /// Attempts made in this round (1…``AfterMeetingRetry/maximumAttempts``).
    public var attempts: Int
    /// When this round started; the webhook's delivery id is built from it.
    public var queuedAt: Date
    public var lastAttemptAt: Date?
    /// Set only while pending after a transient failure.
    public var nextAttemptAt: Date?
    /// Set when the round ended (done or failed).
    public var finishedAt: Date?
    /// The last failure's one line (≤ ``AfterMeetingText/lineLimit``).
    public var lastError: String?
    /// The last success's one line ("2 reminders added", "HTTP 204").
    public var detail: String?
    /// Reminders only: every reminder made, by item key. Kept across rounds.
    public var reminders: [ReminderLink]?
    /// Notes only: the note's file name in the notes folder and the SHA-256 of
    /// the bytes Kleoth wrote. Kept across rounds.
    public var noteFile: String?
    public var noteHash: String?

    public init(
        state: State = .pending,
        trigger: Trigger,
        attempts: Int = 0,
        queuedAt: Date,
        lastAttemptAt: Date? = nil,
        nextAttemptAt: Date? = nil,
        finishedAt: Date? = nil,
        lastError: String? = nil,
        detail: String? = nil,
        reminders: [ReminderLink]? = nil,
        noteFile: String? = nil,
        noteHash: String? = nil
    ) {
        self.state = state
        self.trigger = trigger
        self.attempts = attempts
        self.queuedAt = queuedAt
        self.lastAttemptAt = lastAttemptAt
        self.nextAttemptAt = nextAttemptAt
        self.finishedAt = finishedAt
        self.lastError = lastError
        self.detail = detail
        self.reminders = reminders
        self.noteFile = noteFile
        self.noteHash = noteHash
    }

    /// The most recent moment anything happened to this entry.
    public var lastActivity: Date {
        [finishedAt, lastAttemptAt, queuedAt].compactMap { $0 }.max() ?? queuedAt
    }
}

/// One reminder Kleoth made: the action item's key (a hash of its task, never
/// the text) and the reminder's EventKit identifier.
public struct ReminderLink: Codable, Sendable, Equatable {
    public var itemKey: String
    public var reminderId: String

    public init(itemKey: String, reminderId: String) {
        self.itemKey = itemKey
        self.reminderId = reminderId
    }
}

/// A meeting's `actions.json`, decoded: one entry per action that ever ran
/// there. An entry that does not decode is left out (and left on disk until
/// that action is written again).
public struct AfterMeetingRecord: Sendable, Equatable {
    public var entries: [AfterMeetingAction: AfterMeetingEntry]

    public init(entries: [AfterMeetingAction: AfterMeetingEntry] = [:]) {
        self.entries = entries
    }

    public subscript(action: AfterMeetingAction) -> AfterMeetingEntry? {
        get { entries[action] }
        set { entries[action] = newValue }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// The actions whose round ended in failure, in run order.
    public var failedActions: [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter { entries[$0]?.state == .failed }
    }
}

/// Reads and writes `actions.json` (design §3). Writes are atomic and merge:
/// only the given action's entry is replaced, so other actions' entries,
/// unknown action ids and unknown top-level keys (a newer Kleoth's) survive.
public struct AfterMeetingStore: Sendable {
    public static let fileName = "actions.json"
    public static let formatVersion = 1

    public init() {}

    public func url(in dir: URL) -> URL {
        dir.appendingPathComponent(Self.fileName)
    }

    /// The record, or an empty one when the file is missing or unreadable.
    public func load(in dir: URL) -> AfterMeetingRecord {
        guard let object = rawObject(in: dir), let actions = object["actions"] as? [String: Any] else {
            return AfterMeetingRecord()
        }
        var record = AfterMeetingRecord()
        let decoder = Self.decoder
        for (key, value) in actions {
            guard let action = AfterMeetingAction(rawValue: key),
                  let data = try? JSONSerialization.data(withJSONObject: value),
                  let entry = try? decoder.decode(AfterMeetingEntry.self, from: data) else { continue }
            record[action] = entry
        }
        return record
    }

    /// Writes `entry` as `action`'s, re-reading the file first.
    public func save(_ entry: AfterMeetingEntry, for action: AfterMeetingAction, in dir: URL) throws {
        var object = rawObject(in: dir) ?? [:]
        var actions = object["actions"] as? [String: Any] ?? [:]
        let data = try Self.encoder.encode(entry)
        actions[action.rawValue] = try JSONSerialization.jsonObject(with: data)
        object["actions"] = actions
        object["version"] = Self.formatVersion
        let out = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url(in: dir), options: .atomic)
    }

    // MARK: - Private

    private func rawObject(in dir: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url(in: dir)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    /// The stored form: snake_case keys, ISO 8601 dates (`kleoth actions status --json` prints it).
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// The one-line texts the record and the surfaces show.
public enum AfterMeetingText {
    /// The longest error line kept.
    public static let lineLimit = 300

    /// `text` as one line: control characters and runs of whitespace become
    /// single spaces, trimmed, cut to `limit` characters with "…".
    public static func line(_ text: String, limit: Int = lineLimit) -> String {
        var out = ""
        var lastWasSpace = false
        for scalar in text.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace, !out.isEmpty { out.append(" ") }
                lastWasSpace = true
                continue
            }
            out.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.count > limit {
            out = String(out.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return out
    }

    /// The last non-empty line of `text`, as ``line(_:limit:)``; nil when none.
    public static func lastLine(of text: String, limit: Int = lineLimit) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { line(String($0), limit: limit) }
        return lines.last(where: { !$0.isEmpty })
    }
}
