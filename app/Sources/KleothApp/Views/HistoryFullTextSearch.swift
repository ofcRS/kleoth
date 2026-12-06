import SwiftUI
import KleothCore
import os

/// History's full-text search (meetings-MCP design §7): the same search as
/// `kleoth search` and the MCP server, run off the main actor, one index per
/// meetings folder. Its cache lives in `~/Library/Caches` (a demo launch keeps
/// its own in the temporary folder).
enum HistoryFullTextSearch {
    /// One query's matches: folder name → the best snippet, for meetings that
    /// have every word of the query.
    struct Results: Equatable, Sendable {
        var query: String
        var hits: [String: MeetingSearchHit]
    }

    /// The matches, or nil when the calling task was cancelled first (the
    /// user typed on): the search stops between meetings and passes rather
    /// than finishing for nobody.
    static func search(_ query: String, root: URL) async -> Results? {
        let index = indexes.index(for: root)
        let stop = StopFlag()
        let work = Task.detached(priority: .userInitiated) { () -> Results? in
            let options = MeetingSearchOptions(limit: 1_000, hitsPerMeeting: 1, snippetLength: 140)
            let response = index.search(query, options: options, shouldStop: { stop.isSet })
            guard !response.cancelled else { return nil }
            var hits: [String: MeetingSearchHit] = [:]
            for result in response.results where result.matchedTerms.count == response.terms.count {
                if let hit = result.hits.first { hits[result.id] = hit }
            }
            return Results(query: query, hits: hits)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            stop.set()
        }
    }

    /// Brings the cache up to date in the background (History opening), so
    /// the first search does not wait for it.
    static func warm(root: URL) {
        let index = indexes.index(for: root)
        Task.detached(priority: .utility) { index.refresh() }
    }

    /// Deletes a meeting's words from the search cache now (it went to the Trash).
    static func forget(_ dir: URL) {
        let index = indexes.index(for: dir.deletingLastPathComponent())
        let folder = dir.lastPathComponent
        Task.detached(priority: .utility) { index.forget(folder: folder) }
    }

    private static let indexes = IndexShelf()
}

/// Set once from any thread, read from the search's workers.
private final class StopFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// One `MeetingSearchIndex` per folder, kept for the app's life (it remembers
/// which folders are not meetings, and serializes its refreshes).
private final class IndexShelf: @unchecked Sendable {
    private let lock = NSLock()
    private var indexes: [String: MeetingSearchIndex] = [:]

    func index(for root: URL) -> MeetingSearchIndex {
        lock.lock()
        defer { lock.unlock() }
        if let index = indexes[root.path] { return index }
        let cache: URL? = DemoMode.isOn
            ? FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-demo-search", isDirectory: true)
            : nil
        let index = MeetingSearchIndex(library: MeetingLibrary(root: root), cacheDirectory: cache)
        indexes[root.path] = index
        return index
    }
}

/// A search hit under a History row: where it matched, then the words around
/// it with the matched ones in bold.
struct HistorySearchSnippet: View {
    let hit: MeetingSearchHit

    var body: some View {
        Text(attributed)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.tail)
            .accessibilityLabel("\(place): \(hit.snippet)")
    }

    /// "12:34 · Alice", "Summary", "Action item · Bob", …
    private var place: String {
        switch hit.kind {
        case .transcript:
            let time = hit.start.map { MeetingSearchTime.text($0) }
            return [time, hit.speaker].compactMap { $0 }.joined(separator: " · ")
        case .title: return "Title"
        case .people: return "People"
        case .tldr: return "TL;DR"
        case .overview: return "Summary"
        case .actionItem: return ["Action item", hit.speaker].compactMap { $0 }.joined(separator: " · ")
        case .highlight: return ["Highlight", hit.speaker].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private var attributed: AttributedString {
        var result = AttributedString(place.isEmpty ? "" : place + "  ")
        result.font = .caption.weight(.medium)
        let characters = Array(hit.snippet)
        var position = 0
        for range in hit.matches.sorted(by: { $0.lowerBound < $1.lowerBound })
        where range.lowerBound >= position && range.upperBound <= characters.count {
            result += AttributedString(String(characters[position..<range.lowerBound]))
            var match = AttributedString(String(characters[range]))
            match.font = .caption.bold()
            match.foregroundColor = .primary
            result += match
            position = range.upperBound
        }
        result += AttributedString(String(characters[position...]))
        return result
    }
}

enum MeetingSearchTime {
    /// "4:05" or "1:02:05".
    static func text(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
