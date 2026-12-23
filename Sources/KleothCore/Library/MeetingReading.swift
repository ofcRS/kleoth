import Foundation

// Reading one meeting's summary and transcript, filtering the list, and the
// action items across meetings (meetings-MCP design §2).

extension MeetingLibrary {
    /// `summary.json`, or why it could not be read (nil, nil = none yet).
    public func summary(for listing: MeetingListing) -> (summary: MeetingSummary?, error: String?) {
        guard listing.hasSummary else { return (nil, nil) }
        guard let data = MeetingFiles.read(listing.directory.appendingPathComponent("summary.json")) else {
            return (nil, "summary.json could not be read.")
        }
        do {
            return (try MeetingStore.decodeSummary(data), nil)
        } catch {
            return (nil, "summary.json could not be read (\(Self.describe(error))).")
        }
    }

    /// The transcript with speaker names applied (`MeetingStore`'s decoding,
    /// the one every Kleoth surface uses), or why it could not be read. The
    /// files are read here, never through a link (`MeetingFiles`).
    public func transcript(for listing: MeetingListing) -> (transcript: Transcript?, error: String?) {
        guard listing.hasTranscript else { return (nil, nil) }
        let dir = listing.directory
        guard let data = MeetingFiles.read(dir.appendingPathComponent("transcript.json")) else {
            return (nil, "transcript.json could not be read.")
        }
        let speakers = MeetingFiles.read(dir.appendingPathComponent("speakers.json"), maxBytes: 1 << 20)
            .flatMap(MeetingStore.decodeSpeakerMap)
        do {
            return (try MeetingStore.decodeTranscript(data, tier: listing.transcriptTier, speakerMap: speakers), nil)
        } catch {
            return (nil, "transcript.json could not be read (\(Self.describe(error))).")
        }
    }

    /// `meta.json` as stored (never through a link), or nil.
    public func rawMeta(for listing: MeetingListing) -> JSONValue? {
        guard let data = MeetingFiles.read(listing.directory.appendingPathComponent("meta.json"), maxBytes: 16 << 20) else {
            return nil
        }
        return try? JSONValue.parse(data)
    }

    /// Every action item in the summaries of `listings`, newest meeting first,
    /// in each summary's order, with its tick.
    public func actionItems(in listings: [MeetingListing]) -> [LibraryActionItem] {
        listings.flatMap { listing -> [LibraryActionItem] in
            guard let summary = summary(for: listing).summary, !summary.actionItems.isEmpty else { return [] }
            let ticks = ticks(for: listing)
            return summary.actionItems.enumerated().map { index, item in
                LibraryActionItem(listing: listing, index: index, owner: item.owner, task: item.task, due: item.due,
                                  done: ticks.isDone(item))
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        if error is DecodingError { return "not the expected JSON" }
        return (error as NSError).localizedDescription
    }
}

/// One action item, with the meeting it came from.
public struct LibraryActionItem: Sendable, Equatable {
    public var listing: MeetingListing
    /// Its position in that summary's `action_items`.
    public var index: Int
    public var owner: String
    public var task: String
    public var due: String?
    /// Ticked in Kleoth; nil when the ticks can't be read.
    public var done: Bool?
}

// MARK: - Filters

/// What `list`, `search` and the action items can be narrowed by.
public struct MeetingFilter: Sendable, Equatable {
    /// Inclusive bounds on the meeting's start (or its day without one).
    public var since: Date?
    public var until: Date?
    /// Part of a participant's or a named speaker's name.
    public var participant: String?
    /// Part of the title.
    public var titleText: String?

    public init(since: Date? = nil, until: Date? = nil, participant: String? = nil, titleText: String? = nil) {
        self.since = since
        self.until = until
        self.participant = participant
        self.titleText = titleText
    }

    public var isEmpty: Bool { since == nil && until == nil && participant == nil && titleText == nil }

    public func matches(_ listing: MeetingListing) -> Bool {
        matches(day: listing.day, people: listing.people, title: listing.title)
    }

    /// `day` = the meeting's start, or its day at local midnight without one.
    public func matches(day: Date?, people: [String], title: String) -> Bool {
        if since != nil || until != nil {
            guard let day else { return false }
            if let since, day < since { return false }
            if let until, day > until { return false }
        }
        if let participant, !participant.isEmpty {
            let needle = SearchText.fold(participant)
            guard people.contains(where: { SearchText.fold($0).contains(needle) }) else { return false }
        }
        if let titleText, !titleText.isEmpty {
            guard SearchText.fold(title).contains(SearchText.fold(titleText)) else { return false }
        }
        return true
    }

    /// A `yyyy-MM-dd` day at local midnight.
    static func day(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// `yyyy-MM-dd` (a local day: its start for `since`, its end for `until`)
    /// or a full ISO 8601 date and time.
    public static func parseBound(_ text: String, endOfDay: Bool) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 10 {
            guard let start = day(trimmed) else { return nil }
            if !endOfDay { return start }
            return Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: start)
        }
        return LenientMeta.parseDate(trimmed)
    }
}

// MARK: - Transcript text

/// A transcript as speaker-labelled lines with timestamps
/// (`[00:12:34] Name: text`), read a window at a time.
public enum TranscriptText {
    /// `hh:mm:ss`, or `--:--:--` when the time is unknown.
    public static func timestamp(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--:--" }
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    public static func line(_ utterance: Utterance) -> String {
        head(utterance) + utterance.text
    }

    /// `[hh:mm:ss] Speaker: ` (a name longer than 200 characters is cut).
    static func head(_ utterance: Utterance) -> String {
        let name = utterance.speakerName ?? utterance.speakerId
        let shown = name.count > 200 ? String(name.prefix(199)) + "…" : name
        return "[\(timestamp(utterance.start))] \(shown): "
    }

    /// The utterances from `offset` on (in transcript order) that start inside
    /// `[startSeconds, endSeconds)` and match `speaker`, at most `limit` of them
    /// and at most `maxCharacters` of lines; `nextOffset` continues after the
    /// last one returned when more match.
    ///
    /// A turn longer than the whole window is sent a piece at a time: the
    /// piece ends in `…` (at a space when one is near), `nextOffset` stays on
    /// that turn and `nextCharacterOffset` says where in its text the next
    /// piece starts; passing both back (`offset`, `characterOffset`) reads on,
    /// the piece opening with `…`. `characterOffset` applies to the turn at
    /// `offset` only.
    public static func window(
        _ transcript: Transcript,
        offset: Int = 0,
        characterOffset: Int = 0,
        limit: Int,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        speaker: String? = nil,
        maxCharacters: Int
    ) -> TranscriptWindow {
        let needle = speaker.map(SearchText.fold).flatMap { $0.isEmpty ? nil : $0 }
        func included(_ utterance: Utterance) -> Bool {
            if let startSeconds, (utterance.start ?? 0) < startSeconds { return false }
            if let endSeconds, (utterance.start ?? 0) >= endSeconds { return false }
            if let needle, !SearchText.fold(utterance.speakerName ?? utterance.speakerId).contains(needle) {
                return false
            }
            return true
        }
        let all = transcript.utterances
        let matching = all.indices.filter { included(all[$0]) }
        let firstPosition = matching.firstIndex { $0 >= max(0, offset) } ?? matching.count
        var lines: [TranscriptWindow.Line] = []
        var used = 0
        var position = firstPosition
        var cutByCharacters = false
        var nextCharacterOffset: Int?
        while position < matching.count, lines.count < max(1, limit) {
            let index = matching[position]
            let utterance = all[index]
            let speakerName = utterance.speakerName ?? utterance.speakerId
            let skip = lines.isEmpty && index == offset ? max(0, characterOffset) : 0
            let head = head(utterance) + (skip > 0 ? "…" : "")
            let body = Substring(utterance.text).dropFirst(skip)
            let separator = lines.isEmpty ? 0 : 1
            let bodyCount = body.count
            if used + separator + head.count + bodyCount <= maxCharacters {
                let text = head + body
                used += separator + text.count
                lines.append(.init(index: index, start: utterance.start, speaker: speakerName, text: text))
                position += 1
                continue
            }
            cutByCharacters = true
            if lines.isEmpty {
                // This turn alone is longer than the window: what fits, and where to read on.
                let room = max(1, maxCharacters - head.count - 1)
                var piece = body.prefix(room)
                var consumed = piece.count
                if let space = piece.lastIndex(where: \.isWhitespace),
                   piece.distance(from: piece.startIndex, to: space) >= room / 2 {
                    consumed = piece.distance(from: piece.startIndex, to: space) + 1
                    piece = piece[..<space]
                }
                lines.append(.init(index: index, start: utterance.start, speaker: speakerName, text: head + piece + "…"))
                nextCharacterOffset = skip + consumed
            }
            break
        }
        let next: Int?
        if nextCharacterOffset != nil {
            next = matching[position] // the same turn, read on
        } else {
            next = position < matching.count ? matching[position] : nil
        }
        return TranscriptWindow(
            lines: lines,
            totalUtterances: all.count,
            matchingUtterances: matching.count,
            nextOffset: next,
            cutByCharacters: cutByCharacters,
            nextCharacterOffset: nextCharacterOffset
        )
    }
}

public struct TranscriptWindow: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        /// The utterance's index in the whole transcript.
        public var index: Int
        public var start: Double?
        public var speaker: String
        /// `[hh:mm:ss] Speaker: text`.
        public var text: String
    }

    public var lines: [Line]
    public var totalUtterances: Int
    public var matchingUtterances: Int
    /// Pass as `offset` to read on; nil when nothing more matches.
    public var nextOffset: Int?
    /// Whether the character cap, not `limit`, ended the window.
    public var cutByCharacters: Bool
    /// Set when the last line is a piece of a longer turn: pass it back as
    /// `characterOffset` (with `nextOffset`) for the rest of that turn.
    public var nextCharacterOffset: Int?
    /// Whether the last line is a piece of a longer turn.
    public var cutTurn: Bool { nextCharacterOffset != nil }

    public var text: String { lines.map(\.text).joined(separator: "\n") }
}
