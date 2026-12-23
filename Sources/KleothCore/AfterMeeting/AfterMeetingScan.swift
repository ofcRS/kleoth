import Foundation

/// Every meeting folder's `actions.json` under the meetings folder (design
/// §2): what the app reschedules at launch, History's failure marks, and each
/// action's last result for Settings and `kleoth actions status`. Reads only.
public enum AfterMeetingScan {
    public struct Item: Sendable {
        public var directory: URL
        public var record: AfterMeetingRecord

        public init(directory: URL, record: AfterMeetingRecord) {
            self.directory = directory
            self.record = record
        }
    }

    /// One action's most recent entry anywhere, and its meeting.
    public struct LastResult: Sendable, Equatable {
        public var directory: URL
        public var entry: AfterMeetingEntry

        public init(directory: URL, entry: AfterMeetingEntry) {
            self.directory = directory
            self.entry = entry
        }
    }

    /// The folders directly under `root` that hold an `actions.json` with at
    /// least one entry. Hidden entries and plain files are skipped.
    public static func scan(root: URL) -> [Item] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let store = AfterMeetingStore()
        return folders.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { folder in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  fm.fileExists(atPath: store.url(in: folder).path) else { return nil }
            let record = store.load(in: folder)
            return record.isEmpty ? nil : Item(directory: folder, record: record)
        }
    }

    /// Each action's latest entry across `items` (by its last activity). An
    /// old "not set" failure did nothing and is skipped.
    public static func lastResults(_ items: [Item]) -> [AfterMeetingAction: LastResult] {
        var latest: [AfterMeetingAction: LastResult] = [:]
        for item in items {
            for (action, entry) in item.record.entries where !entry.isSetupFailure {
                if let known = latest[action], known.entry.lastActivity >= entry.lastActivity { continue }
                latest[action] = LastResult(directory: item.directory, entry: entry)
            }
        }
        return latest
    }

    /// A result's meeting as Settings names it: `title`, else when it started,
    /// from the folder's name.
    public static func meetingName(title: String?, folder: String) -> String {
        if let title, title != folder, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        guard let started = MeetingLibrary.folderDate(folder) else { return folder }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter.string(from: started)
    }

    /// The one line Settings, the page and the CLI show for an entry.
    public static func describe(_ entry: AfterMeetingEntry, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let sameDay = calendar.isDate(entry.lastActivity, inSameDayAs: now)
        formatter.dateFormat = sameDay ? "HH:mm" : "d MMM HH:mm"
        switch entry.state {
        case .done:
            let when = formatter.string(from: entry.finishedAt ?? entry.lastActivity)
            return entry.detail.map { "Done · \(when) — \($0)" } ?? "Done · \(when)"
        case .failed:
            let when = formatter.string(from: entry.finishedAt ?? entry.lastActivity)
            return "Failed · \(when) — \(entry.lastError ?? "no reason recorded")"
        case .pending:
            if let next = entry.nextAttemptAt {
                formatter.dateFormat = calendar.isDate(next, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
                let reason = entry.lastError.map { " — \($0)" } ?? ""
                return "Trying again at \(formatter.string(from: next)) (attempt \(entry.attempts + 1) of \(AfterMeetingRetry.maximumAttempts))\(reason)"
            }
            return entry.attempts == 0 ? "Waiting to run" : "Waiting to run (attempt \(entry.attempts + 1) of \(AfterMeetingRetry.maximumAttempts))"
        }
    }
}
