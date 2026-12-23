import ArgumentParser
import Foundation
import KleothCore

// `kleoth list`, `kleoth show`, `kleoth search`: the meetings on disk, read
// only (design docs/plans/2026-12-06-meetings-mcp.md §5).

/// Where the library commands read meetings from.
struct LibraryOptions: ParsableArguments {
    @Option(name: .long, help: ArgumentHelp(
        "The meetings folder (default: output_dir in ~/.config/kleoth/config.json, else ~/Kleoth).",
        valueName: "path"))
    var dir: String?

    var root: URL {
        if let dir { return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true) }
        return Settings.load().outputDir
    }

    var library: MeetingLibrary { MeetingLibrary(root: root) }

    /// The search index for this folder (`KLEOTH_SEARCH_CACHE` moves its cache, for measurements).
    func searchIndex() -> MeetingSearchIndex {
        let cache = ProcessInfo.processInfo.environment["KLEOTH_SEARCH_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return MeetingSearchIndex(library: library, cacheDirectory: cache)
    }

    func validateFolder() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ValidationError("No meetings folder at \(root.path). Pass --dir, or set output_dir in ~/.config/kleoth/config.json.")
        }
    }
}

/// The date filters `list` and `search` share.
struct DateOptions: ParsableArguments {
    @Option(name: .long, help: ArgumentHelp("Meetings on or after this day (yyyy-MM-dd) or time (ISO 8601).", valueName: "date"))
    var since: String?

    @Option(name: .long, help: ArgumentHelp("Meetings on or before this day (yyyy-MM-dd) or time (ISO 8601).", valueName: "date"))
    var until: String?

    @Option(name: .long, help: ArgumentHelp("Meetings with someone whose name contains this.", valueName: "name"))
    var participant: String?

    func filter(titleText: String? = nil) throws -> MeetingFilter {
        var filter = MeetingFilter(participant: participant, titleText: titleText)
        if let since {
            guard let date = MeetingFilter.parseBound(since, endOfDay: false) else {
                throw ValidationError("--since: use yyyy-MM-dd or an ISO 8601 date and time.")
            }
            filter.since = date
        }
        if let until {
            guard let date = MeetingFilter.parseBound(until, endOfDay: true) else {
                throw ValidationError("--until: use yyyy-MM-dd or an ISO 8601 date and time.")
            }
            filter.until = date
        }
        return filter
    }
}

enum LibraryFormat {
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(1, minutes)) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }

    private static let minuteFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static func time(_ listing: MeetingListing) -> String {
        guard let started = listing.startedAt else { return listing.date }
        return minuteFormatter.string(from: started)
    }

    static var boldOn: String { isatty(STDOUT_FILENO) != 0 ? "\u{1B}[1m" : "" }
    static var boldOff: String { isatty(STDOUT_FILENO) != 0 ? "\u{1B}[0m" : "" }

    /// `snippet` with its matched words in bold on a terminal.
    static func highlighted(_ hit: MeetingSearchHit) -> String {
        let on = boldOn, off = boldOff
        guard !on.isEmpty, !hit.matches.isEmpty else { return hit.snippet }
        let characters = Array(hit.snippet)
        var out = ""
        var position = 0
        for range in hit.matches.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= position && range.upperBound <= characters.count {
            out += String(characters[position..<range.lowerBound]) + on + String(characters[range]) + off
            position = range.upperBound
        }
        return out + String(characters[position...])
    }

    static func stderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}

// MARK: - list

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the meetings on disk, newest first."
    )

    @OptionGroup var library: LibraryOptions
    @OptionGroup var dates: DateOptions

    @Option(name: .long, help: ArgumentHelp("Meetings whose title contains this.", valueName: "text"))
    var text: String?

    @Option(name: .long, help: "At most this many meetings (0 = all).")
    var limit: Int = 0

    @Flag(name: .long, help: "Print JSON.")
    var json: Bool = false

    func run() throws {
        try library.validateFolder()
        let filter = try dates.filter(titleText: text)
        var listings = library.library.listings().filter(filter.matches)
        if limit > 0 { listings = Array(listings.prefix(limit)) }
        library.library.prefetchDurations(of: listings)
        if json {
            print(JSONValue.array(listings.map { LibraryJSON.listing($0) }).prettyString())
            return
        }
        if listings.isEmpty {
            LibraryFormat.stderr("No meetings\(filter.isEmpty ? "" : " match") in \(library.root.path).")
            return
        }
        for listing in listings {
            let state = listing.transcriptLabel ?? "untranscribed"
            var line = "\(listing.id)  \(LibraryFormat.time(listing))  \(LibraryFormat.duration(listing.durationSeconds))  [\(state)\(listing.hasSummary ? ", summary" : "")]  \(listing.title)"
            if !listing.people.isEmpty { line += "  (\(listing.people.joined(separator: ", ")))" }
            print(line)
        }
    }
}

// MARK: - show

struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show one meeting: its summary, its transcript or its meta.json.",
        discussion: "A meeting is its folder name, a unique prefix of one (2026-12-04 works), or a path."
    )

    @Argument(help: "The meeting: folder name, unique prefix, or path.")
    var meeting: String

    @OptionGroup var library: LibraryOptions

    @Flag(name: .long, help: "Print the transcript, one timestamped line per turn.")
    var transcript: Bool = false

    @Flag(name: .long, help: "Print meta.json as stored.")
    var meta: Bool = false

    @Option(name: .long, help: ArgumentHelp("Transcript from this many seconds in.", valueName: "seconds"))
    var from: Double?

    @Option(name: .long, help: ArgumentHelp("Transcript up to this many seconds in.", valueName: "seconds"))
    var to: Double?

    @Flag(name: .long, help: "Print JSON.")
    var json: Bool = false

    func run() throws {
        let lib = library.library
        let listing: MeetingListing
        do {
            listing = try lib.resolve(meeting, allowOutside: true)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
        let metaObject: JSONValue? = meta ? lib.rawMeta(for: listing) : nil
        var transcriptWindow: TranscriptWindow?
        var transcriptError: String?
        if transcript {
            let loaded = lib.transcript(for: listing)
            transcriptError = loaded.error ?? (listing.hasTranscript ? nil : "This meeting has no transcript yet.")
            if let full = loaded.transcript {
                transcriptWindow = TranscriptText.window(
                    full, limit: Int.max, startSeconds: from, endSeconds: to, maxCharacters: Int.max)
            }
        }
        let (summary, summaryError) = lib.summary(for: listing)
        let ticks = lib.ticks(for: listing)

        if json {
            var object = LibraryJSON.listing(listing).objectValue ?? [:]
            object["context"] = listing.context ?? .null
            object["summary"] = summary.map { LibraryJSON.summary($0, done: $0.actionItems.map(ticks.isDone)) } ?? .null
            if let summaryError { object["summary_error"] = .string(summaryError) }
            if transcript {
                object["transcript_lines"] = transcriptWindow.map { .array($0.lines.map(LibraryJSON.transcriptLine)) } ?? .null
                if let transcriptError { object["transcript_error"] = .string(transcriptError) }
            }
            if meta { object["meta"] = metaObject ?? .null }
            print(JSONValue.object(object).prettyString())
            return
        }

        if meta {
            print(metaObject?.prettyString() ?? "(no readable meta.json)")
            if !transcript { return }
        }
        if transcript {
            if let transcriptError { throw ValidationError(transcriptError) }
            print(transcriptWindow?.text ?? "")
            return
        }
        print("\(LibraryFormat.boldOn)\(listing.title)\(LibraryFormat.boldOff)")
        var facts = [LibraryFormat.time(listing)]
        let duration = LibraryFormat.duration(listing.durationSeconds)
        if !duration.isEmpty { facts.append(duration) }
        facts.append(listing.transcriptLabel.map { "\($0) transcript" } ?? "no transcript")
        print(facts.joined(separator: " · "))
        if !listing.people.isEmpty { print("With: \(listing.people.joined(separator: ", "))") }
        print("Id: \(listing.id)")
        print("")
        if let summary {
            print("TL;DR: \(summary.tldr)")
            if let overview = summary.overview, !overview.isEmpty { print("\n\(overview)") }
            if !summary.actionItems.isEmpty {
                print("\nAction items:")
                for item in summary.actionItems {
                    let box = ticks.isDone(item).map { $0 ? "[x] " : "[ ] " } ?? ""
                    print("- \(box)\(item.owner): \(item.task)\(item.due.map { " (due \($0))" } ?? "")")
                }
                if ticks == .unreadable { LibraryFormat.stderr("Ticks can't be read (\(MeetingTaskStore.fileName)).") }
            }
        } else if let summaryError {
            print(summaryError)
        } else {
            print("No summary yet.")
        }
        if listing.hasTranscript {
            print("\nTranscript: kleoth show \(listing.id) --transcript")
        }
    }
}

// MARK: - search

struct Search: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Search every meeting's title, people, summary and transcript.",
        discussion: """
        Words match in any form (meeting, meetings; встреча, встречи). "Quoted words" must appear together; \
        a word ending in * matches its beginning. The first search builds a cache in ~/Library/Caches \
        (rebuilt per meeting when its files change; deleting it loses nothing).
        """
    )

    @Argument(help: "What to look for.")
    var query: [String]

    @OptionGroup var library: LibraryOptions
    @OptionGroup var dates: DateOptions

    @Option(name: .long, help: "At most this many meetings.")
    var limit: Int = 10

    @Option(name: .long, help: "Snippets per meeting.")
    var hits: Int = 3

    @Flag(name: .long, help: "Print JSON.")
    var json: Bool = false

    @Flag(name: .long, help: .hidden)
    var stats: Bool = false

    func validate() throws {
        guard (1...500).contains(limit) else { throw ValidationError("--limit must be between 1 and 500.") }
        guard (0...50).contains(hits) else { throw ValidationError("--hits must be between 0 and 50.") }
    }

    func run() throws {
        try library.validateFolder()
        let text = query.joined(separator: " ")
        let options = MeetingSearchOptions(filter: try dates.filter(), limit: limit, hitsPerMeeting: hits)
        let showsProgress = isatty(STDERR_FILENO) != 0 && !json
        let response = library.searchIndex().search(text, options: options) { done, total in
            if showsProgress { FileHandle.standardError.write(Data("\rIndexing meetings for search: \(done)/\(total)".utf8)) }
        }
        if showsProgress, response.refresh.rebuilt > 0 { LibraryFormat.stderr("") }
        if stats {
            LibraryFormat.stderr(String(
                format: "search: %.3f s total, refresh %.3f s (%d meetings, %d rebuilt, %d removed), %d searched, %d matching",
                response.seconds, response.refresh.seconds, response.refresh.meetings, response.refresh.rebuilt,
                response.refresh.removed, response.searchedMeetings, response.matchingMeetings))
        }
        if json {
            print(JSONValue.object([
                "query": .string(text),
                "terms": .array(response.terms.map(JSONValue.string)),
                "matching_meetings": .int(response.matchingMeetings),
                "results": .array(response.results.map { LibraryJSON.searchResult($0) }),
            ]).prettyString())
            return
        }
        if response.terms.isEmpty { throw ValidationError("Nothing to search for in \"\(text)\".") }
        if response.results.isEmpty {
            LibraryFormat.stderr("No meetings mention \(response.terms.joined(separator: ", ")).")
            return
        }
        for result in response.results {
            let coverage = result.matchedTerms.count == response.terms.count
                ? "" : "  (\(result.matchedTerms.count)/\(response.terms.count) terms: \(result.matchedTerms.joined(separator: ", ")))"
            print("\(LibraryFormat.boldOn)\(result.title)\(LibraryFormat.boldOff)  \(result.date)  \(result.id)\(coverage)")
            for hit in result.hits {
                var place = hit.kind.label
                if hit.kind == .transcript {
                    place = "[\(TranscriptText.timestamp(hit.start))] \(hit.speaker ?? "")"
                } else if let speaker = hit.speaker {
                    place += " (\(speaker))"
                }
                print("  \(place): \(LibraryFormat.highlighted(hit))")
            }
            if result.totalHits > result.hits.count { print("  … \(result.totalHits - result.hits.count) more") }
        }
        if response.matchingMeetings > response.results.count {
            print("\(response.matchingMeetings - response.results.count) more meetings match (--limit).")
        }
    }
}
