import Foundation

/// The page of dictations without a view: days, filter and the words of a row.
public enum DictationListing {
    public struct Day: Sendable, Equatable, Identifiable {
        public var id: String
        /// "Today", "Friday".
        public var title: String
        /// "Tue 22 December", "18 December". Nil without a day.
        public var date: String?
        public var entries: [DictationLogEntry]
    }

    public static func days(_ entries: [DictationLogEntry], now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> [Day] {
        var days: [Day] = [], places: [String: Int] = [:]
        let near = DayTitle(now: now, calendar: calendar, locale: locale, weekday: "EEE"), far = DayTitle(now: now, calendar: calendar, locale: locale, weekday: "")
        let weekday = DateFormatter()
        weekday.calendar = calendar
        weekday.locale = locale
        weekday.timeZone = calendar.timeZone
        weekday.setLocalizedDateFormatFromTemplate("EEEE")
        for entry in entries {
            let day = entry.date.map(calendar.startOfDay(for:))
            let id = day.map { String(Int($0.timeIntervalSince1970)) } ?? "undated"
            if let place = places[id] {
                days[place].entries.append(entry)
                continue
            }
            places[id] = days.count
            guard let day else {
                days.append(Day(id: id, title: "Undated", date: nil, entries: [entry]))
                continue
            }
            let relative = near.relative(day)
            days.append(Day(id: id, title: relative ?? weekday.string(from: day), date: relative == nil ? far.date(day) : near.date(day), entries: [entry]))
        }
        return days
    }

    /// In the text, in what was heard and in the app's name.
    public static func matching(_ entries: [DictationLogEntry], _ text: String) -> [DictationLogEntry] {
        guard text.contains(where: { !$0.isWhitespace }) else { return entries }
        return entries.filter { searched($0).contains { $0.range(of: text, options: .caseInsensitive) != nil } }
    }

    static func searched(_ entry: DictationLogEntry) -> [String] { [entry.polishedText, entry.rawText, entry.appName ?? ""] }

    /// What was pasted.
    public static func text(_ entry: DictationLogEntry) -> String {
        let text = entry.polishedText.isEmpty ? entry.rawText : entry.polishedText
        return text.isEmpty ? "(nothing was heard)" : text
    }

    /// The same without line breaks.
    public static func preview(_ entry: DictationLogEntry) -> String {
        text(entry).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Nil when it is what was pasted.
    public static func heard(_ entry: DictationLogEntry) -> String? {
        entry.rawText.isEmpty || entry.polishedText.isEmpty || entry.rawText == entry.polishedText ? nil : entry.rawText
    }

    /// "19 seconds · cleaned up · Russian · Safari".
    public static func line(_ entry: DictationLogEntry) -> String {
        let length = entry.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? ClockTime.spoken(max(1, $0.rounded())) : nil }
        let outcome = entry.fieldContext.flatMap(DictationInsertionPlan.Outcome.init(rawValue:))
        let field: String? = switch outcome {
        case .merged: "merged with the selection"
        case .appended: "added after the selection"
        case .replaced: "replaced the selection"
        case .selectionChanged: "the selection had changed"
        case .cursor, .reference, nil: nil
        }
        return [
            length, outcome == .selectionChanged ? nil : cleaning(entry, outcome), field,
            entry.insertMethod == .clipboard ? "copied, not pasted" : nil, languageName(entry.language), entry.appName.flatMap { $0.isEmpty ? nil : $0 },
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private static func cleaning(_ entry: DictationLogEntry, _ outcome: DictationInsertionPlan.Outcome?) -> String {
        let asHeard = "left as heard"
        if entry.usedRawFallback {
            guard let reason = entry.fallbackReason, !reason.isEmpty else { return asHeard }
            return "\(asHeard): \(reason.hasSuffix(".") ? String(reason.dropLast()) : reason)"
        }
        guard (entry.polishModel ?? "").isEmpty else { return "cleaned up" }
        // The gate knew the selection then; the row doesn't say what it decided.
        guard outcome != .merged, outcome != .appended,
              case .skip(let reason) = PolishGate.decide(rawText: entry.rawText, style: AppStyle.classify(bundleId: entry.appBundleId), alwaysPolish: false),
              let short = PolishGate.shortReason(reason) else { return asHeard }
        return "\(asHeard): \(short)"
    }

    /// Engine and models, for the tooltip.
    public static func help(_ entry: DictationLogEntry) -> String? {
        guard let model = entry.transcriptionModel, !model.isEmpty else { return nil }
        let transcribed = "Transcribed \(model.hasPrefix("whisperkit") ? "on this Mac" : "in the cloud") (\(model))"
        guard !entry.usedRawFallback, let cleaner = entry.polishModel, !cleaner.isEmpty else { return transcribed }
        return "\(transcribed), cleaned up with \(cleaner)"
    }

    /// Why there is no text; nil for a dictation that has one.
    public static func failure(_ entry: DictationLogEntry, hasSound: Bool) -> String? {
        guard entry.isPending else { return nil }
        let reason = entry.transcriptionError.flatMap { $0.isEmpty ? nil : $0 } ?? "The transcription didn't finish."
        return hasSound ? reason : "\(reason) The sound is gone, so it can't be transcribed again."
    }

    /// A closed row for VoiceOver.
    public static func spoken(_ entry: DictationLogEntry, time: String?) -> String {
        let text = failure(entry, hasSound: true).map { "Not transcribed. \($0)" } ?? preview(entry)
        return [time, text, entry.appName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Scribe's three-letter codes too; an unknown one as it is.
    static func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        let name = Locale(identifier: "en_US").localizedString(forLanguageCode: code)
        return name.flatMap { $0.lowercased() == code.lowercased() ? nil : $0 } ?? code.uppercased()
    }
}
