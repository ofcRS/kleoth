import Foundation

/// One meeting's search cache file (meetings-MCP design §4.3): derived from
/// `meta.json`, `summary.json`, `transcript.json` and `speakers.json`, never
/// the source of truth, rebuilt when any of them changes.
///
/// Plain UTF-8 lines:
///
///     KLEOTH-SEARCH 2
///     {"fingerprint": …, "os": …, "title": …, …}   header (JSON)
///      base1 base2 base3 …                         every base form in the meeting, once
///     <kind>\t base1 base2 …                       base-form section: one line per row
///     …
///     <start>\t<speaker>\t<text>                   text section: the same rows, same order
///     …
///
/// A row's base forms line up one to one with `SearchText.tokens(text)`, and
/// every list is space-delimited with a space at both ends, so ` form ` finds
/// exactly one whole token. A token with a second base form (a capital at the
/// start of a sentence: `Стали` = сталь, `стали` = стать) carries it right
/// after its own as ` \u{1F} second`: the marker is a token of its own, so
/// ` second ` still finds it, and readers count the pair as one position. A
/// query looks for its forms in each meeting's vocabulary line, counts them in
/// the base-form section of the meetings that have one, and reads the text
/// section only for the snippets it shows.
enum SearchEntryFormat {
    static let magic = "KLEOTH-SEARCH 2"
    /// Marks the next form as a second base form of the token before it.
    static let alternate: UInt8 = 0x1F
    static let alternateToken = "\u{1F}"
}

/// What a row is: where in the meeting the words come from.
public enum SearchRowKind: String, Sendable, Equatable, CaseIterable {
    case title = "t"
    case people = "p"
    case tldr = "s"
    case overview = "o"
    case actionItem = "a"
    case highlight = "h"
    case transcript = "u"

    /// How much a match here counts against one in the transcript.
    var weight: Double {
        switch self {
        case .title: return 4
        case .people: return 3
        case .tldr, .actionItem: return 2
        case .overview, .highlight: return 1.5
        case .transcript: return 1
        }
    }

    init?(byte: UInt8) {
        self.init(rawValue: String(UnicodeScalar(byte)))
    }

    /// The name the CLI and the MCP tools print.
    public var label: String {
        switch self {
        case .title: return "title"
        case .people: return "participants"
        case .tldr: return "tldr"
        case .overview: return "summary"
        case .actionItem: return "action_item"
        case .highlight: return "highlight"
        case .transcript: return "transcript"
        }
    }
}

struct SearchRow {
    var kind: SearchRowKind
    var start: Double?
    var speaker: String?
    var text: String
}

/// The header line of a cache file.
struct SearchEntryHeader: Codable, Equatable {
    var fingerprint: String
    var os: String
    var title: String
    var date: String
    /// Seconds since 1970, or nil.
    var started: Double?
    var people: [String]
    /// Tokens in all rows: the meeting's length for ranking.
    var tokens: Int
    var rows: Int
    /// Bytes of the base-form section (where the text section starts).
    var formBytes: Int
}

enum SearchEntryBuilder {
    /// The rows of one meeting: title, people, summary, transcript.
    static func rows(listing: MeetingListing, summary: MeetingSummary?, transcript: Transcript?) -> [SearchRow] {
        var rows: [SearchRow] = [SearchRow(kind: .title, start: nil, speaker: nil, text: listing.title)]
        if let other = summary?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !other.isEmpty, other != listing.title {
            rows.append(SearchRow(kind: .title, start: nil, speaker: nil, text: other))
        }
        if !listing.people.isEmpty {
            rows.append(SearchRow(kind: .people, start: nil, speaker: nil, text: listing.people.joined(separator: ", ")))
        }
        if let summary {
            rows.append(SearchRow(kind: .tldr, start: nil, speaker: nil, text: summary.tldr))
            for paragraph in (summary.overview ?? "").components(separatedBy: "\n") {
                let trimmed = paragraph.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { rows.append(SearchRow(kind: .overview, start: nil, speaker: nil, text: trimmed)) }
            }
            for item in summary.actionItems {
                var text = "\(item.owner): \(item.task)"
                if let due = item.due, !due.isEmpty { text += " (due \(due))" }
                rows.append(SearchRow(kind: .actionItem, start: nil, speaker: item.owner, text: text))
            }
            for group in summary.perSpeakerHighlights {
                for highlight in group.highlights {
                    rows.append(SearchRow(kind: .highlight, start: nil, speaker: group.speaker, text: highlight))
                }
            }
        }
        for utterance in transcript?.utterances ?? [] {
            rows.append(SearchRow(
                kind: .transcript,
                start: utterance.start,
                speaker: utterance.speakerName ?? utterance.speakerId,
                text: utterance.text
            ))
        }
        return rows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The cache file for `rows`.
    static func encode(header: SearchEntryHeader, rows: [SearchRow], lemmatizer: Lemmatizer) -> Data {
        var vocabulary = Set<String>()
        var forms = ""
        var texts = ""
        var tokenCount = 0
        for row in rows {
            let text = clean(row.text)
            let positions = SearchText.tokens(text).map { lemmatizer.indexForms($0) }
            tokenCount += positions.count
            for formsHere in positions { vocabulary.formUnion(formsHere) }
            let line = positions.map { $0.joined(separator: " \(SearchEntryFormat.alternateToken) ") }.joined(separator: " ")
            forms += "\(row.kind.rawValue)\t \(line) \n"
            let start = row.start.map { String(format: "%.2f", $0) } ?? "-"
            texts += "\(start)\t\(clean(row.speaker ?? ""))\t\(text)\n"
        }
        var finished = header
        finished.tokens = tokenCount
        finished.rows = rows.count
        finished.formBytes = forms.utf8.count
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let headerLine = (try? encoder.encode(finished)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let vocabLine = " " + vocabulary.sorted().joined(separator: " ") + " "
        return Data("\(SearchEntryFormat.magic)\n\(headerLine)\n\(vocabLine)\n\(forms)\(texts)".utf8)
    }

    /// Tabs and line breaks would end a field or a row.
    static func clean(_ text: String) -> String {
        guard text.contains(where: { $0 == "\t" || $0.isNewline }) else { return text }
        return String(text.map { $0 == "\t" || $0.isNewline ? " " : $0 })
    }
}

/// A cache file, read: its header and where its sections sit. Every number
/// in the header is checked against the file before it is used (without
/// arithmetic that can overflow): a file that does not add up is no entry,
/// and the meeting is rebuilt.
struct SearchEntry {
    let folder: String
    let data: Data
    let header: SearchEntryHeader
    let vocabulary: Range<Int>
    let forms: Range<Int>
    let texts: Range<Int>

    init?(folder: String, data: Data) {
        let parsed: (SearchEntryHeader, Range<Int>, Int)? = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            let count = raw.count
            func lineEnd(from start: Int) -> Int? {
                guard start < count, let hit = memchr(base + start, 0x0A, count - start) else { return nil }
                return UnsafeRawPointer(hit) - base
            }
            guard let magicEnd = lineEnd(from: 0),
                  String(decoding: UnsafeRawBufferPointer(rebasing: raw[0..<magicEnd]), as: UTF8.self) == SearchEntryFormat.magic,
                  let headerEnd = lineEnd(from: magicEnd + 1),
                  let vocabEnd = lineEnd(from: headerEnd + 1) else { return nil }
            let headerBytes = Data(UnsafeRawBufferPointer(rebasing: raw[(magicEnd + 1)..<headerEnd]))
            guard let header = try? JSONDecoder().decode(SearchEntryHeader.self, from: headerBytes) else { return nil }
            return (header, (headerEnd + 1)..<vocabEnd, vocabEnd + 1)
        }
        guard let (header, vocabulary, formsStart) = parsed, formsStart <= data.count else { return nil }
        let available = data.count - formsStart
        // A token takes two bytes at least (a form and its space), a row a kind, a tab and a newline.
        guard header.formBytes >= 0, header.formBytes <= available,
              header.tokens >= 0, header.tokens <= header.formBytes / 2,
              header.rows >= 0, header.rows <= header.formBytes / 3,
              header.started?.isFinite ?? true else { return nil }
        let formsEnd = formsStart + header.formBytes // ≤ data.count, checked above
        if header.formBytes > 0 {
            guard data[data.startIndex + formsEnd - 1] == 0x0A else { return nil }
        }
        self.folder = folder
        self.data = data
        self.header = header
        self.vocabulary = vocabulary
        self.forms = formsStart..<formsEnd
        self.texts = formsEnd..<data.count
    }
}

// MARK: - Byte search

enum ByteSearch {
    /// Whether `needle` occurs in `range` of `raw`.
    static func contains(_ needle: [UInt8], in raw: UnsafeRawBufferPointer, range: Range<Int>) -> Bool {
        guard !needle.isEmpty, range.count >= needle.count, let base = raw.baseAddress else { return false }
        return needle.withUnsafeBytes { n in
            memmem(base + range.lowerBound, range.count, n.baseAddress!, needle.count) != nil
        }
    }

    /// Calls `body` with every offset in `range` where `needle` starts, in order.
    static func forEachOccurrence(
        of needle: [UInt8], in raw: UnsafeRawBufferPointer, range: Range<Int>, _ body: (Int) -> Void
    ) {
        guard !needle.isEmpty, let base = raw.baseAddress else { return }
        needle.withUnsafeBytes { n in
            var position = range.lowerBound
            while range.upperBound - position >= needle.count,
                  let hit = memmem(base + position, range.upperBound - position, n.baseAddress!, needle.count) {
                let offset = UnsafeRawPointer(hit) - base
                body(offset)
                // Tokens are space-delimited: the next one can start at the closing space.
                position = offset + max(1, needle.count - 1)
            }
        }
    }

    /// The start offset of every line in `range` (each line ends with a newline).
    static func lineStarts(in raw: UnsafeRawBufferPointer, range: Range<Int>) -> [Int] {
        guard let base = raw.baseAddress else { return [] }
        var starts: [Int] = []
        var position = range.lowerBound
        while position < range.upperBound {
            starts.append(position)
            guard let hit = memchr(base + position, 0x0A, range.upperBound - position) else { break }
            position = UnsafeRawPointer(hit) - base + 1
        }
        return starts
    }

    /// The line starting at `start` (without its newline).
    static func line(at start: Int, in raw: UnsafeRawBufferPointer, upTo limit: Int) -> Substring {
        guard let base = raw.baseAddress, start < limit else { return "" }
        let end: Int
        if let hit = memchr(base + start, 0x0A, limit - start) {
            end = UnsafeRawPointer(hit) - base
        } else {
            end = limit
        }
        return Substring(String(decoding: UnsafeRawBufferPointer(rebasing: raw[start..<end]), as: UTF8.self))
    }
}
