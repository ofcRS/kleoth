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
    /// Webhook only: this round's delivery id (a UUID), the same for every
    /// retry of the round, new with every round (review item 7).
    public var deliveryId: String?
    /// When the user dismissed this round's failure on the meeting page: no
    /// mark in History any more. A new round starts without it.
    public var dismissedAt: Date?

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
        noteHash: String? = nil,
        deliveryId: String? = nil,
        dismissedAt: Date? = nil
    ) {
        self.deliveryId = deliveryId
        self.dismissedAt = dismissedAt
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
/// there. An entry that does not decode (a newer Kleoth's state, a hand
/// edit) is not in `entries` but in `unreadable`: it still counts as run
/// (never started again by itself), its reminder ids and note fields are
/// salvaged for a Run again, and it stays on disk verbatim until that action
/// is written again (review item 13).
public struct AfterMeetingRecord: Sendable, Equatable {
    public var entries: [AfterMeetingAction: AfterMeetingEntry]
    /// Actions whose entry is there but does not decode → what could be
    /// salvaged from it (reminders, note file and hash; the rest default).
    public var unreadable: [AfterMeetingAction: AfterMeetingEntry]

    public init(entries: [AfterMeetingAction: AfterMeetingEntry] = [:],
                unreadable: [AfterMeetingAction: AfterMeetingEntry] = [:]) {
        self.entries = entries
        self.unreadable = unreadable
    }

    public subscript(action: AfterMeetingAction) -> AfterMeetingEntry? {
        get { entries[action] }
        set { entries[action] = newValue }
    }

    public var isEmpty: Bool { entries.isEmpty && unreadable.isEmpty }

    /// Whether `action` has an entry at all, readable or not: it ran (or waits).
    /// An old "not set" failure (``AfterMeetingEntry/isSetupFailure``) did
    /// nothing and does not count: the next summary the app writes runs it.
    public func hasRun(_ action: AfterMeetingAction) -> Bool {
        shown(action) != nil
    }

    /// The entry the meeting page and Settings show for `action`: the
    /// readable one, else one Kleoth can't read (shown as failed); nil when
    /// none, or when it is an old "not set" failure (shown as never run).
    public func shown(_ action: AfterMeetingAction) -> AfterMeetingEntry? {
        if let entry = entries[action] { return entry.isSetupFailure ? nil : entry }
        return unreadable[action]
    }

    /// The actions whose round ended in failure and was not dismissed, in run
    /// order. An old "not set" failure is none.
    public var failedActions: [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter {
            guard let entry = entries[$0] else { return false }
            return entry.state == .failed && entry.dismissedAt == nil && !entry.isSetupFailure
        }
    }

    /// ``failedActions`` among `enabled` (the READY actions,
    /// `AfterMeetingSetup.readyActions`): History marks only a failure the
    /// user can still act on (review item 11).
    public func failedActions(among enabled: [AfterMeetingAction]) -> [AfterMeetingAction] {
        failedActions.filter(enabled.contains)
    }
}

/// Reads and writes `actions.json` (design §3). Writes are atomic and merge:
/// only the given action's entry is replaced, so other actions' entries,
/// unknown action ids and unknown top-level keys (a newer Kleoth's) survive.
/// Every read-modify-write holds `.actions.lock` (`flock`, milliseconds), so
/// two processes on one meeting (the app and `kleoth actions run`, two app
/// copies) never lose each other's entries (review item 12).
public struct AfterMeetingStore: Sendable {
    public static let fileName = "actions.json"
    public static let formatVersion = 1
    /// Held for each read-modify-write of `actions.json`.
    public static let writeLockName = ".actions.lock"
    /// Held across an attempt: a second process skips the meeting.
    public static let runLockName = ".actions-run.lock"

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
            guard let action = AfterMeetingAction(rawValue: key) else { continue }
            // `data(withJSONObject:)` raises on anything but an object or a list.
            if let value = value as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: value),
               let entry = try? decoder.decode(AfterMeetingEntry.self, from: data) {
                record[action] = entry
            } else {
                record.unreadable[action] = Self.salvaged(value)
            }
        }
        return record
    }

    /// Writes `entry` as `action`'s, re-reading the file first, under the lock.
    public func save(_ entry: AfterMeetingEntry, for action: AfterMeetingAction, in dir: URL) throws {
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.writeLockName), wait: true)
        defer { lock?.release() }
        try saveUnlocked(entry, for: action, in: dir)
    }

    /// Read-modify-write of `action`'s entry under the lock: `body` sees the
    /// record as it is on disk now and returns the entry to write (nil
    /// writes nothing). Returns what was written.
    @discardableResult
    public func update(
        _ action: AfterMeetingAction, in dir: URL, _ body: (AfterMeetingRecord) throws -> AfterMeetingEntry?
    ) throws -> AfterMeetingEntry? {
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.writeLockName), wait: true)
        defer { lock?.release() }
        guard let entry = try body(load(in: dir)) else { return nil }
        try saveUnlocked(entry, for: action, in: dir)
        return entry
    }

    /// Adds or replaces the reminder of `link.itemKey` in the `reminders`
    /// entry's raw JSON, so everything else in the file stays as it is, also
    /// what this version doesn't know. False, and nothing written: there is no
    /// entry, or it (or its list) is not what Kleoth writes.
    @discardableResult
    public func addReminder(_ link: ReminderLink, in dir: URL) throws -> Bool {
        let name = AfterMeetingAction.reminders.rawValue
        func entry(_ object: [String: Any]?) -> [String: Any]? {
            (object?["actions"] as? [String: Any])?[name] as? [String: Any]
        }
        guard entry(rawObject(in: dir)) != nil else { return false }    // no lock file either
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.writeLockName), wait: true)
        defer { lock?.release() }
        guard var object = rawObject(in: dir), var actions = object["actions"] as? [String: Any],
              var entry = entry(object) else { return false }
        let stored = entry["reminders"] ?? NSNull()
        guard stored is NSNull || stored is [Any] else { return false }

        var links = stored as? [Any] ?? []
        func isSame(_ value: Any) -> Bool { (value as? [String: Any])?["item_key"] as? String == link.itemKey }
        var replaced = links.first(where: isSame) as? [String: Any] ?? ["item_key": link.itemKey]
        replaced["reminder_id"] = link.reminderId
        if let index = links.firstIndex(where: isSame) {
            links[index] = replaced
            links = links.enumerated().filter { $0.offset <= index || !isSame($0.element) }.map(\.element)
        } else {
            links.append(replaced)
        }
        entry["reminders"] = links
        actions[name] = entry
        object["actions"] = actions
        try writeUnlocked(object, in: dir)
        return true
    }

    private func saveUnlocked(_ entry: AfterMeetingEntry, for action: AfterMeetingAction, in dir: URL) throws {
        var object = rawObject(in: dir) ?? [:]
        var actions = object["actions"] as? [String: Any] ?? [:]
        let data = try Self.encoder.encode(entry)
        actions[action.rawValue] = try JSONSerialization.jsonObject(with: data)
        object["actions"] = actions
        object["version"] = Self.formatVersion
        try writeUnlocked(object, in: dir)
    }

    private func writeUnlocked(_ object: [String: Any], in dir: URL) throws {
        let out = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url(in: dir), options: .atomic)
    }

    /// What an entry that does not decode still tells: the reminders it made
    /// and the note it wrote, so a Run again neither duplicates nor forgets
    /// them. Shown as failed with a reason; never written back by itself.
    static func salvaged(_ value: Any) -> AfterMeetingEntry {
        let object = value as? [String: Any] ?? [:]
        let links = (object["reminders"] as? [[String: Any]] ?? []).compactMap { link -> ReminderLink? in
            guard let key = link["item_key"] as? String, let id = link["reminder_id"] as? String else { return nil }
            return ReminderLink(itemKey: key, reminderId: id)
        }
        return AfterMeetingEntry(
            state: .failed, trigger: .automatic, queuedAt: Date(timeIntervalSince1970: 0),
            lastError: "Its record in actions.json couldn't be read (a newer Kleoth's?).",
            reminders: links.isEmpty ? nil : links,
            noteFile: object["note_file"] as? String, noteHash: object["note_hash"] as? String)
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

/// An advisory `flock` on a file next to `actions.json` (0600, made when
/// missing). `wait: false` gives up at once when another process holds it.
/// Per open file: two holders in one process exclude each other too.
public final class AfterMeetingLock: @unchecked Sendable {
    private var fd: Int32

    /// Nil when the lock is held elsewhere (`wait: false`) or the file
    /// cannot be opened (a folder Kleoth cannot write: the write fails anyway).
    public convenience init?(_ url: URL, wait: Bool) {
        guard case .acquired(let fd) = Self.lock(url, wait: wait) else { return nil }
        self.init(fd: fd)
    }

    private init(fd: Int32) {
        self.fd = fd
    }

    /// What a non-blocking try came to.
    public enum TryResult {
        case acquired(AfterMeetingLock)
        /// Another process holds it.
        case busy
        /// The lock file cannot be opened (a folder Kleoth cannot write).
        case unavailable
    }

    /// The lock at `url` without waiting, telling "held elsewhere" from
    /// "cannot be had" (which must not read as busy forever).
    public static func tryLock(_ url: URL) -> TryResult {
        switch lock(url, wait: false) {
        case .acquired(let fd): return .acquired(AfterMeetingLock(fd: fd))
        case .busy: return .busy
        case .unavailable: return .unavailable
        }
    }

    private enum Raw { case acquired(Int32), busy, unavailable }

    private static func lock(_ url: URL, wait: Bool) -> Raw {
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .unavailable }
        while flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) != 0 {
            let error = errno
            if error == EINTR { continue }
            close(fd)
            return error == EWOULDBLOCK ? .busy : .unavailable
        }
        return .acquired(fd)
    }

    public func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }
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

    /// The longest line of someone else's output kept (a command's error
    /// output, a webhook receiver's reply).
    public static let outputLineLimit = 160

    /// The last non-empty line of a program's or receiver's output, made safe
    /// to keep in `actions.json` and show in Settings (review item 6): one
    /// line, at most `limit` characters, with e-mail addresses, password-like
    /// link values and passcode lines removed (personal context's scrubber)
    /// and anything that looks like a credential (`token: …`, `Bearer …`, a
    /// long opaque run of letters and digits) replaced. Nil when none.
    public static func scrubbedLastLine(of text: String, limit: Int = outputLineLimit) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { String($0) }
        guard let last = lines.last(where: { !line($0).isEmpty }) else { return nil }
        var out = String(last.prefix(4 * limit))
        out = replacing(credentialWord, in: out, with: "$1 [removed]")
        out = replacing(opaqueRun, in: out, with: "[removed]")
        out = PersonalContextPrompt.scrubbed(out)
        let result = line(out, limit: limit)
        return result.isEmpty ? nil : result
    }

    private static let credentialWord = try! NSRegularExpression(
        pattern: #"\b(bearer|basic|token|api[_-]?key|secret|password|passwd|pwd|authorization|auth)\b\s*[:=]?\s*[^\s,;]+"#,
        options: [.caseInsensitive])
    private static let opaqueRun = try! NSRegularExpression(pattern: #"\b[A-Za-z0-9_\-]{32,}\b"#)

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
