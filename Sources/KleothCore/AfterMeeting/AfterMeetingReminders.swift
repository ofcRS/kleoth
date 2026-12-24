import CryptoKit
import Foundation

/// One reminder to make, decided from an action item (design §6).
public struct ReminderDraft: Sendable, Equatable {
    /// The action item's key (``AfterMeetingReminders/itemKey(_:)``).
    public var itemKey: String
    public var title: String
    public var notes: String
    public var url: String
    /// Set only when the summary's `due` is a plain `yyyy-MM-dd`.
    public var dueDay: DateComponents?

    public init(itemKey: String, title: String, notes: String, url: String, dueDay: DateComponents? = nil) {
        self.itemKey = itemKey
        self.title = title
        self.notes = notes
        self.url = url
        self.dueDay = dueDay
    }
}

/// What the Reminders action needs from EventKit: the app's `ReminderStore`
/// in production, a fake in tests. Every call may suspend; none is ever made
/// on the main thread by the app's implementation.
public protocol RemindersBackend: Sendable {
    /// Full access to reminders is granted.
    func hasAccess() async -> Bool
    /// The list to add to: `identifier`'s when set (it must still exist and be
    /// writable), else a writable list titled `defaultTitle`, made when none
    /// exists. Returns the list's identifier and title.
    func resolveList(identifier: String?, defaultTitle: String) async throws -> (id: String, title: String)
    /// Saves one reminder in the list and returns its identifier.
    func create(_ draft: ReminderDraft, inList listId: String) async throws -> String
    /// The reminders that carry `link` (Kleoth's own, for that meeting), in
    /// every list and completed or not: one the user moved, or one whose
    /// record write failed, is not made twice (review item 16). Empty: there
    /// are none. A search that failed throws: it says nothing about what is there.
    func remindersMade(link: String) async throws -> [MadeReminder]
}

/// A reminder found by its meeting's link.
public struct MadeReminder: Sendable, Equatable {
    public var id: String
    /// As it is now: the user may have changed it.
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// What a click on Add to Reminders came to.
public enum ReminderAddResult: Sendable, Equatable {
    case added(Int, alreadyThere: Int, list: String)
    /// Another action runs on this meeting right now.
    case busy
    case noAccess
    /// Why, in one line.
    case failed(String)
}

/// Why the backend could not do its part.
public enum RemindersBackendError: Error, Equatable, Sendable {
    case noAccess
    /// The list picked in Settings is gone or read-only.
    case listMissing
    /// No list could be made (no account to put it in, or EventKit refused).
    case cannotMakeList(String)
    /// EventKit refused to save a reminder.
    case saveFailed(String)
    /// The search for the meeting's reminders gave no result.
    case searchFailed
}

/// Action B — the summary's action items as reminders (design §6). Pure: the
/// choice of items, the reminders' text, and the idempotent sync over a
/// ``RemindersBackend``.
public enum AfterMeetingReminders {
    /// The names that mean the user as an owner: `speakers.json`'s `speaker_0`
    /// (the microphone lane), the name set in Settings, "You" and "Me".
    public static func userNames(speakerNames: [String: String], userName: String) -> Set<String> {
        var names: Set<String> = ["you", "me"]
        for name in [speakerNames["speaker_0"], userName] {
            if let key = name.map(normalized), !key.isEmpty { names.insert(key) }
        }
        return names
    }

    /// Whether `owner` names nobody: `unassigned` (the prompt's own word),
    /// empty, or what `SummaryContent` would replace with it.
    public static func isUnassigned(_ owner: String) -> Bool {
        let key = normalized(owner)
        return key.isEmpty || key == "unassigned" || SummaryContent.isNoOwner(owner)
    }

    /// The action items to make reminders for: the user's own and unassigned
    /// ones, or all with `everyone`; one per key, first wins; blank tasks out.
    public static func items(in summary: MeetingSummary, userNames: Set<String>, everyone: Bool) -> [ActionItem] {
        var seen = Set<String>()
        return summary.actionItems.filter { item in
            guard !AfterMeetingText.line(item.task).isEmpty else { return false }
            guard everyone || isUnassigned(item.owner) || userNames.contains(normalized(item.owner)) else { return false }
            return seen.insert(itemKey(item)).inserted
        }
    }

    /// The first 16 hex of SHA-256 over the task, lower-cased, whitespace
    /// collapsed: the same task reworded is a new item; the owner does not count.
    public static func itemKey(_ item: ActionItem) -> String {
        let digest = SHA256.hash(data: Data(normalized(item.task).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The reminder for `item` from `meeting`. No e-mail address in it (a
    /// bare-address owner or title becomes the part before the @: review item 10);
    /// the key is still the task's as the summary has it.
    public static func draft(for item: ActionItem, meeting: AfterMeetingMeeting, userNames: Set<String>) -> ReminderDraft {
        let name = Summarizer.participantName
        var notes = ["\(AfterMeetingText.line(name(meeting.title), limit: 200)) · \(meeting.date)"]
        let owner = AfterMeetingText.line(item.owner, limit: 100)
        if !isUnassigned(owner), !userNames.contains(normalized(owner)) { notes.append("Owner: \(name(owner))") }
        let due = AfterMeetingText.line(name(item.due ?? ""), limit: 100)
        if !due.isEmpty, due.lowercased() != "null" { notes.append("Due: \(due)") }
        notes.append(meeting.link)
        return ReminderDraft(
            itemKey: itemKey(item),
            title: AfterMeetingText.line(name(item.task), limit: 250),
            notes: notes.joined(separator: "\n"),
            url: meeting.link,
            dueDay: dueDay(item.due)
        )
    }

    /// `yyyy-MM-dd` → a date-only due day; anything else (Friday, next week) nil.
    public static func dueDay(_ text: String?) -> DateComponents? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.count == 10 else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    /// The tasks Add to Reminders beside "Tasks" takes: ``items(in:userNames:everyone:)``
    /// without the ticked ones and those in `made` (the record's: also one the
    /// user deleted since). A tick that can't be read counts as open.
    public static func openItems(in summary: MeetingSummary, userNames: Set<String>, everyone: Bool, made: [ReminderLink],
                                 isDone: (ActionItem) -> Bool?) -> [ActionItem] {
        let made = Set(made.map(\.itemKey))
        return items(in: summary, userNames: userNames, everyone: everyone).filter {
            isDone($0) != true && !made.contains(itemKey($0))
        }
    }

    /// Adds `items`, whoever owns them, by a click and whatever the
    /// automation's switch says. One already there, in any list, is left alone;
    /// a deleted one is made again. Holds the meeting's run lock. The ids go
    /// into the action's entry when there is one: without one nothing is
    /// written, so the automation's first round still runs here.
    /// `meeting` is as ``AfterMeetingMeeting/load(from:)`` gives it, like the
    /// engine's: the titles are compared.
    public static func add(_ items: [ActionItem], of meeting: AfterMeetingMeeting, settings: AfterMeetingSettings,
                           userName: String, backend: any RemindersBackend, store: AfterMeetingStore = .init(),
                           deadline: TimeInterval = 120) async -> ReminderAddResult {
        let names = userNames(speakerNames: meeting.speakerNames, userName: userName)
        var seen = Set<String>()
        let drafts = items.map { draft(for: $0, meeting: meeting, userNames: names) }
            .filter { !$0.title.isEmpty && seen.insert($0.itemKey).inserted }
        guard !drafts.isEmpty else { return .failed("There is no task to add.") }

        let dir = meeting.directory
        var runLock: AfterMeetingLock?
        switch AfterMeetingLock.tryLock(dir.appendingPathComponent(AfterMeetingStore.runLockName)) {
        case .acquired(let lock): runLock = lock
        case .busy: return .busy
        case .unavailable: break    // a folder Kleoth can't write: nothing runs there either
        }
        defer { runLock?.release() }

        let record = store.load(in: dir)
        let recorded = (record[.reminders] ?? record.unreadable[.reminders])?.reminders ?? []
        do {
            return try await withStop(seconds: deadline) { isStopped in
                guard await backend.hasAccess() else { return .noAccess }
                do throws(RoundError) {
                    let round = try await makeMissing(drafts, link: meeting.link, recorded: recorded, settings: settings,
                                                      backend: backend, isStopped: isStopped) { link in
                        // The reminder is there either way; without its id the next click finds it by title.
                        _ = try? store.addReminder(link, in: dir)
                    }
                    return .added(round.made, alreadyThere: round.found, list: round.list)
                } catch {
                    if case .reminders(let reason, _) = error, reason as? RemindersBackendError == .noAccess { return .noAccess }
                    return .failed(line(of: outcome(for: error)))
                }
            }
        } catch {
            return .failed(noAnswer(within: deadline))
        }
    }

    /// Makes the reminders not made yet (keys in `existing` are skipped: a
    /// reminder the user completed or deleted is never made again). Each one
    /// made is passed to `made` at once, so a failure part-way keeps them;
    /// when `made` cannot record one, the round stops and its retry adopts
    /// what is already there (``RemindersBackend/remindersMade(link:)``).
    /// `isStopped` is asked before each one: true once nobody waits any more.
    public static func sync(
        meeting: AfterMeetingMeeting,
        settings: AfterMeetingSettings,
        userName: String,
        existing: [ReminderLink],
        backend: any RemindersBackend,
        isStopped: @escaping @Sendable () -> Bool = { false },
        made: @Sendable (ReminderLink) throws -> Void
    ) async -> AfterMeetingOutcome {
        guard await backend.hasAccess() else {
            return .permanent("Kleoth has no access to Reminders: allow it in System Settings → Privacy & Security → Reminders.")
        }
        let names = userNames(speakerNames: meeting.speakerNames, userName: userName)
        let chosen = items(in: meeting.summary, userNames: names, everyone: settings.remindersEveryone)
        let done = Set(existing.map(\.itemKey))
        let drafts = chosen.map { draft(for: $0, meeting: meeting, userNames: names) }.filter { !done.contains($0.itemKey) }
        guard !drafts.isEmpty else {
            if chosen.isEmpty { return .done(settings.remindersEveryone ? "No tasks" : "No tasks for you") }
            return .done("Nothing new: \(chosen.count) already in Reminders")
        }
        do throws(RoundError) {
            let round = try await makeMissing(drafts, link: meeting.link, recorded: existing, settings: settings,
                                              backend: backend, isStopped: isStopped, made: made)
            let found = round.found > 0 ? " (\(round.found) already there)" : ""
            return .done("\(round.made) reminder\(round.made == 1 ? "" : "s") added to “\(AfterMeetingText.line(round.list, limit: 80))”\(found)")
        } catch {
            return outcome(for: error)
        }
    }

    // MARK: - Shared by the click and the automation

    /// Why ``makeMissing`` ended early.
    private enum RoundError: Error {
        case reminders(any Error, madeSoFar: Int)
        case record(any Error)
        case stopped
    }

    /// Finds each draft's reminder or makes it, and passes both kinds to `made`.
    private static func makeMissing(
        _ drafts: [ReminderDraft], link: String, recorded: [ReminderLink], settings: AfterMeetingSettings,
        backend: any RemindersBackend, isStopped: @Sendable () -> Bool, made: @Sendable (ReminderLink) throws -> Void
    ) async throws(RoundError) -> (made: Int, found: Int, list: String) {
        guard !isStopped() else { throw .stopped }
        var there: [MadeReminder]
        let list: (id: String, title: String)
        do {
            // Before the list, which may have to be made: a failed search makes nothing.
            there = try await backend.remindersMade(link: link)
        } catch {
            throw .reminders(error, madeSoFar: 0)
        }
        guard !isStopped() else { throw .stopped }
        do {
            list = try await backend.resolveList(
                identifier: settings.remindersList.isEmpty ? nil : settings.remindersList,
                defaultTitle: AfterMeetingSettings.defaultListTitle)
        } catch {
            throw .reminders(error, madeSoFar: 0)
        }
        var count = 0
        var found = 0
        for draft in drafts {
            guard !isStopped() else { throw .stopped }
            let id: String
            if let known = reminder(for: draft, recorded: recorded, among: there) {
                id = known.id
                there.removeAll { $0.id == id }     // one reminder stands for one task
                found += 1
            } else {
                do {
                    id = try await backend.create(draft, inList: list.id)
                    count += 1
                } catch {
                    throw .reminders(error, madeSoFar: count)
                }
            }
            do {
                try made(ReminderLink(itemKey: draft.itemKey, reminderId: id))
            } catch {
                throw .record(error)
            }
        }
        return (count, found, list.title)
    }

    /// The draft's reminder among those with the meeting's link. The title
    /// first: an id written by another Mac may mean nothing here. Then the
    /// recorded id: the user may have changed the title.
    private static func reminder(for draft: ReminderDraft, recorded: [ReminderLink], among there: [MadeReminder]) -> MadeReminder? {
        let title = normalized(draft.title)
        if let same = there.first(where: { normalized($0.title) == title }) { return same }
        let ids = Set(recorded.filter { $0.itemKey == draft.itemKey }.map(\.reminderId))
        return there.first { ids.contains($0.id) }
    }

    /// ``withDeadline(seconds:operation:)`` for work that makes things: it goes
    /// on by itself after the deadline, and `isStopped` tells it.
    static func withStop<T: Sendable>(
        seconds: TimeInterval, _ work: @escaping @Sendable (_ isStopped: @escaping @Sendable () -> Bool) async -> T
    ) async throws -> T {
        let flag = StopFlag()
        do {
            return try await withDeadline(seconds: seconds) { await work { flag.isSet } }
        } catch {
            flag.set()
            throw error
        }
    }

    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    static func noAnswer(within seconds: TimeInterval) -> String {
        "Reminders didn't answer within \(Int(seconds)) s."
    }

    private static func outcome(for error: RoundError) -> AfterMeetingOutcome {
        switch error {
        case .reminders(let reason, let count): return outcome(for: reason, madeSoFar: count)
        case .record(let reason): return .transient("Couldn't record a reminder in actions.json: \(reason.localizedDescription)")
        case .stopped: return .transient("Reminders took too long.")
        }
    }

    private static func line(of outcome: AfterMeetingOutcome) -> String {
        switch outcome {
        case .done(let line): return line ?? ""
        case .transient(let line, _), .permanent(let line): return line
        }
    }

    static func outcome(for error: any Error, madeSoFar: Int = 0) -> AfterMeetingOutcome {
        let kept = madeSoFar > 0 ? " (\(madeSoFar) added before it)" : ""
        switch error as? RemindersBackendError {
        case .noAccess?:
            return .permanent("Kleoth has no access to Reminders: allow it in System Settings → Privacy & Security → Reminders.")
        case .listMissing?:
            return .permanent("The Reminders list picked in Settings is gone: pick another.")
        case .cannotMakeList(let reason)?:
            return .permanent("Couldn't make the Kleoth list in Reminders: \(reason)")
        case .saveFailed(let reason)?:
            return .transient("Reminders refused a reminder: \(reason)\(kept)")
        case .searchFailed?:
            return .transient("Reminders didn't answer.")
        case nil:
            return .transient("Reminders: \(error.localizedDescription)\(kept)")
        }
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
