import EventKit
import Foundation
import KleothCore

/// Apple Reminders for the after-meeting action (design 2026-12-06 §6): the
/// app's `RemindersBackend`. The `CalendarStore` idiom: one long-lived
/// `EKEventStore`, made at the first use with full access and dropped at the
/// first use without it; every EventKit call on one serial queue, never on
/// the main thread. Never asks for access by itself: only `requestAccess()`,
/// which Settings calls when the user turns the switch on, and never on a
/// demo launch.
///
/// Full access is the least that works: Reminders has no write-only level
/// (only events do: Apple TN3152), and finding the Kleoth list again needs to
/// read the lists.
final class ReminderStore: RemindersBackend, @unchecked Sendable {
    static let shared = ReminderStore()

    private let queue = DispatchQueue(label: "dev.kleoth.reminders", qos: .utility)
    /// Touched on `queue` only.
    private var store: EKEventStore?

    private init() {}

    enum Access: Equatable {
        case granted, notAsked, refused
    }

    /// The current access, without asking. A demo launch is always `refused`.
    static var access: Access {
        guard !DemoMode.isOn else { return .refused }
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        default: return .refused
        }
    }

    /// Shows the system's prompt (once; afterwards it answers at once with the
    /// stored choice). True when full access is granted.
    func requestAccess() async -> Bool {
        guard !DemoMode.isOn else { return false }
        if Self.access == .granted { return true }
        let granted = (try? await EKEventStore().requestFullAccessToReminders()) ?? false
        queue.async { self.store = nil }    // the next use starts a store that sees the new access
        return granted
    }

    /// The writable reminder lists, by title, for Settings' picker.
    func lists() async -> [(id: String, title: String)] {
        await onQueue { store in
            store.calendars(for: .reminder)
                .filter(\.allowsContentModifications)
                .map { (id: $0.calendarIdentifier, title: $0.title) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } ?? []
    }

    // MARK: - RemindersBackend

    func hasAccess() async -> Bool {
        Self.access == .granted
    }

    func resolveList(identifier: String?, defaultTitle: String) async throws -> (id: String, title: String) {
        let result: Result<(id: String, title: String), RemindersBackendError>? = await onQueue { store in
            if let identifier {
                guard let calendar = store.calendar(withIdentifier: identifier),
                      calendar.allowsContentModifications else { return .failure(.listMissing) }
                return .success((calendar.calendarIdentifier, calendar.title))
            }
            if let existing = store.calendars(for: .reminder)
                .first(where: { $0.title == defaultTitle && $0.allowsContentModifications }) {
                return .success((existing.calendarIdentifier, existing.title))
            }
            // The default list's account first; one that can't take a new list
            // (some Exchange or managed accounts) falls through to iCloud, then On
            // My Mac (review item 16).
            let candidates = [store.defaultCalendarForNewReminders()?.source].compactMap { $0 }
                + store.sources.filter { $0.sourceType == .calDAV && $0.title == "iCloud" }
                + store.sources.filter { $0.sourceType == .local }
            var sources: [EKSource] = []
            for source in candidates where !sources.contains(where: { $0.sourceIdentifier == source.sourceIdentifier }) {
                sources.append(source)
            }
            guard !sources.isEmpty else {
                return .failure(.cannotMakeList("no Reminders account to put it in: make a list in Reminders and pick it in Settings"))
            }
            var refusals: [String] = []
            for source in sources {
                let calendar = EKCalendar(for: .reminder, eventStore: store)
                calendar.title = defaultTitle
                calendar.source = source
                do {
                    try store.saveCalendar(calendar, commit: true)
                    return .success((calendar.calendarIdentifier, calendar.title))
                } catch {
                    refusals.append("\(source.title): \(error.localizedDescription)")
                }
            }
            return .failure(.cannotMakeList(
                "no account would take a new list (\(refusals.joined(separator: "; "))): make one in Reminders and pick it in Settings"))
        }
        guard let result else { throw RemindersBackendError.noAccess }
        return try result.get()
    }

    func create(_ draft: ReminderDraft, inList listId: String) async throws -> String {
        let result: Result<String, RemindersBackendError>? = await onQueue { store in
            guard let calendar = store.calendar(withIdentifier: listId) else { return .failure(.listMissing) }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = calendar
            reminder.title = draft.title
            reminder.notes = draft.notes
            reminder.url = URL(string: draft.url)
            if let due = draft.dueDay {
                var day = due
                day.calendar = Calendar(identifier: .gregorian)
                reminder.dueDateComponents = day    // a day, no time: no alarm
            }
            do {
                try store.save(reminder, commit: true)
                return .success(reminder.calendarItemIdentifier)
            } catch {
                return .failure(.saveFailed(error.localizedDescription))
            }
        }
        guard let result else { throw RemindersBackendError.noAccess }
        return try result.get()
    }

    func remindersMade(link: String) async throws -> [MadeReminder] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard Self.access == .granted else {
                    self.store = nil
                    continuation.resume(throwing: RemindersBackendError.noAccess)
                    return
                }
                let store = self.store ?? EKEventStore()
                self.store = store
                // Every list: the user may have moved one, or picked another list since.
                // Completed ones too: a reminder the user ticked off is never made again.
                store.fetchReminders(matching: store.predicateForReminders(in: nil)) { reminders in
                    guard let reminders else {
                        continuation.resume(throwing: RemindersBackendError.searchFailed)
                        return
                    }
                    var found: [MadeReminder] = []
                    for reminder in reminders {
                        let notesLink = (reminder.notes ?? "").split(separator: "\n").contains { $0 == link }
                        guard notesLink || reminder.url?.absoluteString == link, let title = reminder.title else { continue }
                        found.append(MadeReminder(id: reminder.calendarItemIdentifier, title: title))
                    }
                    continuation.resume(returning: found)
                }
            }
        }
    }

    // MARK: - Private

    /// `body` with the store, on the queue; nil without full access.
    private func onQueue<T: Sendable>(_ body: @escaping @Sendable (EKEventStore) -> T) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard Self.access == .granted else {
                    self.store = nil
                    continuation.resume(returning: nil)
                    return
                }
                let current = self.store ?? EKEventStore()
                self.store = current
                continuation.resume(returning: body(current))
            }
        }
    }
}
