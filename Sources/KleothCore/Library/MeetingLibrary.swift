import Foundation

/// The meetings folder read as a library: every meeting in it listed, one
/// found by name, prefix or path (design `docs/plans/2026-12-06-meetings-mcp.md`
/// §2). Read-only: nothing here writes into the folder.
///
/// A meeting is a top-level folder holding `meta.json`, `transcript.json` or
/// a meeting audio file — the History list's rule (`RecordingController
/// .loadRecentMeetings`), plus a transcript without either. Hidden folders and
/// Kleoth's own non-meeting folders (`dictations`, `screen-recordings`,
/// `context`) are never meetings. Every file is read tolerantly: a missing,
/// half-written or newer `meta.json` lists the meeting with what can be read.
public struct MeetingLibrary: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// Folder names under the library that are never meetings.
    public static let reservedFolderNames: Set<String> = ["context", "dictations", "screen-recordings"]

    /// The audio files a meeting folder can hold, best first (as History's
    /// `meetingAudioURL`).
    static let audioFileNames = ["meeting.m4a", "combined.m4a", "mic.m4a", "system.m4a"]

    /// An `.m4a` no larger than this holds no audio (the bare header is 28 bytes).
    static let headerOnlyAudioBytes = 512

    // MARK: - Listing

    /// Every meeting, newest first: by `started_at`, else the folder's
    /// modification date (a meeting with `meta.json`) or the time in its name
    /// (`meeting-yyyy-MM-dd-HHmmss`, one without) — History's order.
    public func listings() -> [MeetingListing] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let library = self
        return Parallel.map(entries) { library.listing(at: $0) }
            .compactMap { $0 }
            .sorted { lhs, rhs in
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
                return lhs.id > rhs.id
            }
    }

    /// Finds the audio length of each of `listings` at once, on every core,
    /// before they are printed one by one (`durationSeconds` is then known).
    public func prefetchDurations(of listings: [MeetingListing]) {
        AudioDurations.prefetch(listings.compactMap(\.audioURL))
    }

    /// The meeting in `dir`, or nil when `dir` is not a meeting folder. A
    /// folder that is a link, and files that are links, never count
    /// (`MeetingFiles`): nothing outside the meeting folder is read.
    public func listing(at dir: URL) -> MeetingListing? {
        let dir = dir.standardizedFileURL
        let name = dir.lastPathComponent
        guard !name.hasPrefix("."), !Self.reservedFolderNames.contains(name),
              let modified = MeetingFiles.directoryModified(dir) else { return nil }
        let hasMetaFile = MeetingFiles.isRegularFile(dir.appendingPathComponent("meta.json"))
        let hasTranscript = MeetingFiles.isRegularFile(dir.appendingPathComponent("transcript.json"))
        let audio = Self.audioURL(in: dir)
        guard hasMetaFile || hasTranscript || audio != nil else { return nil }

        let meta = hasMetaFile ? LenientMeta.read(dir.appendingPathComponent("meta.json")) : nil
        let folderDate = Self.folderDate(name)
        let started = meta?.startedAt
        let sortDate = meta != nil ? (started ?? modified) : (folderDate ?? modified)
        let day = meta?.date ?? Self.dayString(started ?? folderDate ?? modified)
        let title: String
        if let metaTitle = meta?.title {
            title = metaTitle
        } else {
            title = Self.recoveredTitle(name: name, started: folderDate)
        }
        return MeetingListing(
            id: name,
            directory: dir,
            title: title,
            date: day,
            startedAt: started ?? (meta == nil ? folderDate : nil),
            participants: meta?.participants ?? [],
            speakers: Self.speakerNames(in: dir),
            transcriptTier: hasTranscript ? meta?.transcriptTier : nil,
            languageCode: meta?.languageCode,
            hasTranscript: hasTranscript,
            hasSummary: MeetingFiles.isRegularFile(dir.appendingPathComponent("summary.json")),
            hasMetadata: meta != nil,
            audioURL: audio,
            context: meta?.context,
            sortDate: sortDate
        )
    }

    // MARK: - Finding one meeting

    /// The meeting `reference` names: a folder name, a unique prefix of one
    /// (`meeting-` may be left out, so `2026-12-04` works), or a path to a
    /// meeting folder. `allowOutside` lets a path name a folder outside the
    /// library (the CLI's `show`); the MCP server never does.
    public func resolve(_ reference: String, allowOutside: Bool = false) throws -> MeetingListing {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MeetingLibraryError.emptyReference }

        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
            let inside = url.deletingLastPathComponent().path == root.resolvingSymlinksInPath().path
            guard allowOutside || inside else { throw MeetingLibraryError.outsideLibrary(trimmed) }
            guard let listing = listing(at: url) else { throw MeetingLibraryError.notAMeeting(trimmed) }
            return listing
        }

        let all = listings()
        if let exact = all.first(where: { $0.id == trimmed }) { return exact }
        let lowered = trimmed.lowercased()
        let matches = all.filter {
            let id = $0.id.lowercased()
            return id.hasPrefix(lowered) || (id.hasPrefix("meeting-") && id.dropFirst("meeting-".count).hasPrefix(lowered))
        }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw MeetingLibraryError.notFound(trimmed) }
        throw MeetingLibraryError.ambiguous(trimmed, candidates: matches.prefix(10).map(\.id), total: matches.count)
    }

    // MARK: - Helpers

    static func audioURL(in dir: URL) -> URL? {
        for name in audioFileNames {
            let url = dir.appendingPathComponent(name)
            if let info = MeetingFiles.regularFile(url), info.size > headerOnlyAudioBytes { return url }
        }
        return nil
    }

    /// The names in `speakers.json` that are names (not `speaker_N`), in id order.
    static func speakerNames(in dir: URL) -> [String] {
        guard let data = MeetingFiles.read(dir.appendingPathComponent("speakers.json"), maxBytes: 1 << 20),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let names = object["names"] as? [String: Any] else { return [] }
        var seen = Set<String>()
        return names.keys.sorted().compactMap { key -> String? in
            guard let name = (names[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, !name.hasPrefix("speaker_"), seen.insert(name).inserted else { return nil }
            return name
        }
    }

    /// The start time in a `meeting-yyyy-MM-dd-HHmmss[-n]` folder name.
    static func folderDate(_ name: String) -> Date? {
        guard name.hasPrefix("meeting-") else { return nil }
        let stamp = Array(name.dropFirst("meeting-".count).prefix(17))
        guard stamp.count == 17, stamp[4] == "-", stamp[7] == "-", stamp[10] == "-" else { return nil }
        func number(_ range: Range<Int>) -> Int? { Int(String(stamp[range])) }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(13..<15), let second = number(15..<17) else { return nil }
        return Calendar.current.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    static func dayString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// History's title for a folder with audio and no `meta.json`.
    static func recoveredTitle(name: String, started: Date?) -> String {
        guard let started else { return "Recording · \(name)" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, HH:mm"
        return "Recording · \(formatter.string(from: started))"
    }
}

/// One meeting as the library lists it.
public struct MeetingListing: Sendable, Equatable {
    /// The folder name: the meeting's stable id.
    public var id: String
    public var directory: URL
    public var title: String
    /// `yyyy-MM-dd`: `meta.json`'s day, else the start's.
    public var date: String
    public var startedAt: Date?
    /// `meta.json` `participants` (the calendar's names).
    public var participants: [String]
    /// Names given to speakers (`speakers.json`), generic ids left out.
    public var speakers: [String]
    /// `TranscriptTier` raw value, only while the meeting has a transcript.
    public var transcriptTier: String?
    public var languageCode: String?
    public var hasTranscript: Bool
    public var hasSummary: Bool
    /// Whether `meta.json` was there and readable.
    public var hasMetadata: Bool
    /// The best audio file (`meeting.m4a`, else …), when one holds audio.
    public var audioURL: URL?
    public var hasAudio: Bool { audioURL != nil }
    /// `meta.json` `context`, as stored: every key, including ones newer than this reader.
    public var context: JSONValue?
    /// What the list is ordered by (newest first).
    public var sortDate: Date

    /// The recording's length from its audio file (History's source), probed
    /// on first use and remembered per file version; nil without readable audio.
    public var durationSeconds: Double? { AudioDurations.seconds(of: audioURL) }

    /// "on-device", "cloud", or nil without a transcript.
    public var transcriptLabel: String? {
        guard hasTranscript else { return nil }
        return TranscriptTier.isSOTA(transcriptTier) ? "cloud" : "on-device"
    }

    /// Everyone named on the meeting: participants, then speaker names not among them.
    public var people: [String] {
        var seen = Set(participants.map { $0.lowercased() })
        return participants + speakers.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The day the meeting belongs to, as a date at local midnight (for filters).
    public var day: Date? {
        startedAt ?? MeetingFilter.day(date)
    }
}

public enum MeetingLibraryError: Error, LocalizedError, Equatable {
    case emptyReference
    case notFound(String)
    case ambiguous(String, candidates: [String], total: Int)
    case notAMeeting(String)
    case outsideLibrary(String)

    public var errorDescription: String? {
        switch self {
        case .emptyReference:
            return "No meeting given. Pass a meeting id (its folder name), a unique prefix of one, or a path."
        case .notFound(let reference):
            return "No meeting matches \"\(reference)\". List meetings to see their ids."
        case .ambiguous(let reference, let candidates, let total):
            let more = total > candidates.count ? " and \(total - candidates.count) more" : ""
            return "\"\(reference)\" matches \(total) meetings: \(candidates.joined(separator: ", "))\(more). Use more of the id."
        case .notAMeeting(let path):
            return "\(path) is not a meeting folder (no meta.json, transcript.json or audio)."
        case .outsideLibrary(let path):
            return "\(path) is not in the meetings folder."
        }
    }
}

// MARK: - meta.json, read tolerantly

/// What the library needs from `meta.json`, read field by field so a missing
/// key, a newer key or a changed type never hides a meeting
/// (`MeetingMetadata`'s synthesized decoding requires `participants` and
/// `consent_acknowledged`).
struct LenientMeta {
    var title: String?
    var date: String?
    var startedAt: Date?
    var participants: [String]
    var transcriptTier: String?
    var languageCode: String?
    var context: JSONValue?

    static func read(_ url: URL) -> LenientMeta? {
        guard let data = MeetingFiles.read(url, maxBytes: 16 << 20),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return LenientMeta(object)
    }

    init(_ object: [String: Any]) {
        func string(_ key: String) -> String? {
            guard let value = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        title = string("title")
        startedAt = string("started_at").flatMap(Self.parseDate)
        if let day = string("date"), day.count >= 10 {
            date = String(day.prefix(10))
        } else {
            date = nil
        }
        participants = (object["participants"] as? [Any] ?? []).compactMap {
            ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        transcriptTier = string("transcript_tier")
        languageCode = string("language_code")
        context = (object["context"] as? [String: Any]).map { JSONValue(any: $0) }
    }

    static func parseDate(_ text: String) -> Date? {
        if let date = plainISO.date(from: text) { return date }
        return fractionalISO.date(from: text)
    }

    // Thread-safe for parsing (Foundation's formatters are, since macOS 10.9).
    nonisolated(unsafe) private static let plainISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
