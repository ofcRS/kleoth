import Foundation

/// The small facts of a meeting's page, as it shows them.
/// `userNames`: `AfterMeetingReminders.userNames(speakerNames:userName:)`.
public enum MeetingPageFacts {
    public enum Owner: Sendable, Equatable { case you, nobody, named(String) }

    /// "Yesterday, 15:00 · 42 min · Odile, Bram and you", without what isn't known.
    public static func line(day: String?, time: String?, seconds: Double?, people: String?) -> String {
        let start = [day, time].compactMap { $0 }.joined(separator: ", ")
        let length = seconds.flatMap { $0 > 0 ? LengthText.short($0) : nil }
        return [start.isEmpty ? nil : start, length, people].compactMap { $0 }.joined(separator: " · ")
    }

    /// Those known by name, each once, and whether the user is one of them.
    public static func names(_ metadata: MeetingMetadata?, speakerNames: [String: String], userNames: Set<String>) -> (names: [String], you: Bool) {
        let attendees = metadata?.context?.calendarAttendees ?? []
        var names: [String] = [], seen = Set<String>(), you = false
        func add(_ raw: String) {
            let name = Summarizer.participantName(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            let key = AfterMeetingReminders.normalized(name)
            if isUser(raw, attendees: attendees, userNames: userNames) {
                you = true
            } else if !key.isEmpty, key != "them", !isNumbered(key), !AfterMeetingReminders.isUnassigned(name), seen.insert(key).inserted {
                names.append(name)
            }
        }
        metadata?.participants.forEach(add)
        for (id, name) in speakerNames.sorted(by: { $0.key.compare($1.key, options: .numeric) == .orderedAscending }) {
            if id == "speaker_0" { you = true } else { add(name) }
        }
        return (names, you)
    }

    /// "Odile, Bram and you", at most four names. Nil when nobody but the user
    /// is known.
    public static func people(_ metadata: MeetingMetadata?, speakerNames: [String: String], userNames: Set<String>) -> String? {
        let (names, you) = names(metadata, speakerNames: speakerNames, userNames: userNames)
        guard !names.isEmpty else { return nil }
        let all = names + (you ? ["you"] : [])
        if names.count > 4 {
            let others = all.count - 4
            return names.prefix(4).joined(separator: ", ") + (others == 1 ? " and 1 other" : " and \(others) others")
        }
        return all.count == 1 ? all[0] : all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1]
    }

    /// The calendar event knows best: by address, else by name. A guest can
    /// have the user's name, but not the address.
    private static func isUser(_ name: String, attendees: [MeetingAttendee], userNames: Set<String>) -> Bool {
        if let address = CalendarParticipants.normalizedAddress(name),
           let attendee = attendees.first(where: { CalendarParticipants.normalizedAddress($0.email) == address }) {
            return attendee.isUser
        }
        let key = AfterMeetingReminders.normalized(name)
        let named = attendees.filter { $0.displayName.map(AfterMeetingReminders.normalized) == key }
        if !named.isEmpty { return named.allSatisfy(\.isUser) }
        return userNames.contains(key)
    }

    /// "speaker_2", "Speaker 3": nobody's name.
    private static func isNumbered(_ key: String) -> Bool {
        key.hasPrefix("speaker") && !key.dropFirst(7).isEmpty && key.dropFirst(7).allSatisfy { $0 == "_" || $0 == " " || $0.isNumber }
    }

    public static func owner(_ owner: String, userNames: Set<String>) -> Owner {
        if userNames.contains(AfterMeetingReminders.normalized(owner)) { return .you }
        if AfterMeetingReminders.isUnassigned(owner) { return .nobody }
        return .named(Summarizer.participantName(SpeakerDisplay.name(id: owner, name: nil)))
    }

    /// As the summary wrote it; nil for "" and "null".
    public static func due(_ due: String?) -> String? {
        let text = due?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty || text.lowercased() == "null" ? nil : text
    }

    /// `due` for the page: a plain ISO date short, as this Mac writes dates, with
    /// the year only when it isn't this one. Anything else as written.
    public static func shownDue(_ due: String?, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        guard let text = self.due(due) else { return nil }
        guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return text }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        // Read and written in one zone, so the day can't shift.
        let utc = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let day = DateComponents(calendar: calendar, year: parts[0], month: parts[1], day: parts[2])
        guard day.isValidDate, let date = day.date else { return text }
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate(calendar.component(.year, from: now) == parts[0] ? "dMMM" : "dMMMy")
        return formatter.string(from: date)
    }

    /// The first paragraph and the others.
    public static func overview(_ text: String?) -> (first: String, rest: String?)? {
        let lines = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first?.isEmpty == false else { return nil }
        let first = lines.prefix { !$0.allSatisfy(\.isWhitespace) }
        let rest = lines.dropFirst(first.count).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (first.joined(separator: "\n"), rest.isEmpty ? nil : rest)
    }

    /// "en" and "eng" are English; nil for a code nobody knows.
    public static func language(_ code: String?) -> String? { Summarizer.languageName(for: code) }

    /// The tasks that say something.
    public static func tasks(_ items: [ActionItem]) -> [ActionItem] {
        items.filter { !AfterMeetingText.line($0.task).isEmpty }
    }

    /// The words beside its box.
    public static func task(_ item: ActionItem) -> String { item.task.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How many aren't ticked; nil when the ticks can't be read.
    public static func open(_ tasks: [ActionItem], ticks: MeetingTicks) -> Int? {
        guard case .done = ticks else { return nil }
        return tasks.filter { ticks.isDone($0) != true }.count
    }

    /// `overview` after Show All.
    public static func whole(_ overview: (first: String, rest: String?)) -> String {
        [overview.first, overview.rest].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Those who said something, without empty lines.
    public static func said(_ highlights: [SpeakerHighlight]) -> [SpeakerHighlight] {
        highlights.compactMap { person in
            let lines = person.highlights.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return lines.isEmpty ? nil : SpeakerHighlight(speaker: person.speaker, highlights: lines)
        }
    }
}
