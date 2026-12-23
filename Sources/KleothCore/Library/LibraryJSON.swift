import Foundation

/// The JSON shapes `kleoth … --json` prints and the MCP tools return: one
/// definition, so both stay the same (meetings-MCP design §3). snake_case,
/// stable keys; a missing value is `null`, never an absent key.
public enum LibraryJSON {
    /// ISO 8601 with the local offset, e.g. `2026-12-04T14:00:04+03:00`.
    public static func timestamp(_ date: Date?) -> JSONValue {
        guard let date else { return .null }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return .string(formatter.string(from: date))
    }

    /// One meeting in a list. `path` is left out for MCP clients unless asked.
    public static func listing(_ listing: MeetingListing, includePath: Bool = true) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(listing.id),
            "title": .string(listing.title),
            "date": .string(listing.date),
            "started_at": timestamp(listing.startedAt),
            "duration_seconds": .optional(listing.durationSeconds, places: 0),
            "participants": .array(listing.participants.map(JSONValue.string)),
            "speakers": .array(listing.speakers.map(JSONValue.string)),
            "transcript": .optional(listing.transcriptLabel),
            "language": .optional(listing.languageCode),
            "has_summary": .bool(listing.hasSummary),
        ]
        if includePath { object["path"] = .string(listing.directory.path) }
        return .object(object)
    }

    /// `done`: each task's tick, by its position in `summary`; null where it can't be read.
    public static func summary(_ summary: MeetingSummary, done: [Bool?]) -> JSONValue {
        .object([
            "title": .optional(summary.title),
            "tldr": .string(summary.tldr),
            "overview": .optional(summary.overview),
            "action_items": .array(summary.actionItems.enumerated().map { index, item in
                .object([
                    "owner": .string(item.owner), "task": .string(item.task), "due": .optional(item.due),
                    "done": .optional(done.indices.contains(index) ? done[index] : nil),
                ])
            }),
            "per_speaker_highlights": .array(summary.perSpeakerHighlights.map { group in
                .object(["speaker": .string(group.speaker), "highlights": .array(group.highlights.map(JSONValue.string))])
            }),
        ])
    }

    public static func actionItem(_ item: LibraryActionItem) -> JSONValue {
        .object([
            "meeting_id": .string(item.listing.id),
            "meeting_title": .string(item.listing.title),
            "date": .string(item.listing.date),
            "owner": .string(item.owner),
            "task": .string(item.task),
            "due": .optional(item.due),
            "done": .optional(item.done),
        ])
    }

    public static func hit(_ hit: MeetingSearchHit) -> JSONValue {
        .object([
            "where": .string(hit.kind.label),
            "speaker": .optional(hit.speaker),
            "start_seconds": .optional(hit.start, places: 1),
            "timestamp": hit.start.map { .string(TranscriptText.timestamp($0)) } ?? .null,
            "snippet": .string(hit.snippet),
        ])
    }

    public static func searchResult(_ result: MeetingSearchResult, includePath: Bool = true) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(result.id),
            "title": .string(result.title),
            "date": .string(result.date),
            "started_at": timestamp(result.startedAt),
            "participants": .array(result.people.map(JSONValue.string)),
            "matched_terms": .array(result.matchedTerms.map(JSONValue.string)),
            "score": .optional(result.score, places: 3),
            "total_hits": .int(result.totalHits),
            "hits": .array(result.hits.map(hit)),
        ]
        if includePath { object["path"] = .string(result.directory.path) }
        return .object(object)
    }

    public static func transcriptLine(_ line: TranscriptWindow.Line) -> JSONValue {
        .object([
            "index": .int(line.index),
            "start_seconds": .optional(line.start, places: 1),
            "speaker": .string(line.speaker),
            "line": .string(line.text),
        ])
    }
}
