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
    /// The reminders in the list that carry `link` in their notes (Kleoth's
    /// own, for that meeting), title → identifier: a round whose record write
    /// failed adopts them instead of making them twice (review item 16).
    func remindersMade(inList listId: String, link: String) async -> [String: String]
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

    /// Makes the reminders not made yet (keys in `existing` are skipped: a
    /// reminder the user completed or deleted is never made again). Each one
    /// made is passed to `made` at once, so a failure part-way keeps them;
    /// when `made` cannot record one, the round stops and its retry adopts
    /// what is already in the list (``RemindersBackend/remindersMade(inList:link:)``).
    public static func sync(
        meeting: AfterMeetingMeeting,
        settings: AfterMeetingSettings,
        userName: String,
        existing: [ReminderLink],
        backend: any RemindersBackend,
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
            if chosen.isEmpty { return .done(settings.remindersEveryone ? "No action items" : "No action items for you") }
            return .done("Nothing new: \(chosen.count) already in Reminders")
        }
        let list: (id: String, title: String)
        do {
            list = try await backend.resolveList(
                identifier: settings.remindersList.isEmpty ? nil : settings.remindersList,
                defaultTitle: AfterMeetingSettings.defaultListTitle)
        } catch {
            return outcome(for: error)
        }
        // Already in the list but not in the record (its write failed last time): adopted, not made again.
        let inList = await backend.remindersMade(inList: list.id, link: meeting.link)
        var count = 0
        var adopted = 0
        for draft in drafts {
            let id: String
            if let known = inList[draft.title] {
                id = known
                adopted += 1
            } else {
                do {
                    id = try await backend.create(draft, inList: list.id)
                    count += 1
                } catch {
                    return outcome(for: error, madeSoFar: count)
                }
            }
            do {
                try made(ReminderLink(itemKey: draft.itemKey, reminderId: id))
            } catch {
                return .transient("Couldn't record a reminder in actions.json: \(error.localizedDescription)")
            }
        }
        let found = adopted > 0 ? " (\(adopted) already there)" : ""
        return .done("\(count) reminder\(count == 1 ? "" : "s") added to “\(AfterMeetingText.line(list.title, limit: 80))”\(found)")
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
        case nil:
            return .transient("Reminders: \(error.localizedDescription)\(kept)")
        }
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
