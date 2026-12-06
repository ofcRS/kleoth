import Foundation

/// What every action reads from a meeting folder: its id, title, date, start,
/// people, summary, and (when there is one) transcript. Loaded once per
/// attempt, off the main actor.
public struct AfterMeetingMeeting: Sendable {
    public var directory: URL
    /// The folder name: the meeting's stable id (`kleoth://meeting/<id>`).
    public var id: String
    public var title: String
    /// `yyyy-MM-dd`.
    public var date: String
    public var startedAt: Date?
    /// `meta.json`'s raw `started_at`, for the command's environment.
    public var startedAtText: String?
    public var participants: [String]
    public var languageCode: String?
    public var transcriptTier: String?
    public var durationSeconds: Double?
    public var summary: MeetingSummary
    public var transcript: Transcript?
    public var metadata: MeetingMetadata
    /// `speakers.json`, id → name (`speaker_0` is the user's own lane).
    public var speakerNames: [String: String]

    public init(
        directory: URL, id: String, title: String, date: String, startedAt: Date? = nil, startedAtText: String? = nil,
        participants: [String] = [], languageCode: String? = nil, transcriptTier: String? = nil,
        durationSeconds: Double? = nil, summary: MeetingSummary, transcript: Transcript? = nil,
        metadata: MeetingMetadata, speakerNames: [String: String] = [:]
    ) {
        self.directory = directory
        self.id = id
        self.title = title
        self.date = date
        self.startedAt = startedAt
        self.startedAtText = startedAtText
        self.participants = participants
        self.languageCode = languageCode
        self.transcriptTier = transcriptTier
        self.durationSeconds = durationSeconds
        self.summary = summary
        self.transcript = transcript
        self.metadata = metadata
        self.speakerNames = speakerNames
    }

    /// Why a meeting cannot be acted on: permanent for every action.
    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case missing
        case noSummary
        case unreadable(String)

        public var description: String {
            switch self {
            case .missing: "The meeting folder is gone."
            case .noSummary: "This meeting has no summary yet."
            case .unreadable(let file): "Couldn't read this meeting's \(file)."
            }
        }
    }

    /// Reads `dir`. A summary is required (it is the trigger); `meta.json`
    /// falls back to the listing's title and date for an old folder; a
    /// transcript is optional.
    public static func load(from dir: URL) throws -> AfterMeetingMeeting {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LoadError.missing
        }
        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
        let summary: MeetingSummary
        do {
            guard let loaded = try store.loadSummary(in: dir) else { throw LoadError.noSummary }
            summary = loaded
        } catch let error as LoadError {
            throw error
        } catch {
            throw LoadError.unreadable("summary.json")
        }
        let listing = MeetingLibrary(root: dir.deletingLastPathComponent()).listing(at: dir)
        let id = dir.lastPathComponent
        let metadata = (try? store.loadMetadata(in: dir))
            ?? MeetingMetadata(title: listing?.title ?? id, date: listing?.date ?? "",
                               participants: listing?.participants ?? [])
        let title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let transcript = try? store.loadTranscript(in: dir)
        return AfterMeetingMeeting(
            directory: dir,
            id: id,
            title: title.isEmpty ? (listing?.title ?? id) : title,
            date: metadata.date.isEmpty ? (listing?.date ?? "") : metadata.date,
            startedAt: listing?.startedAt,
            startedAtText: metadata.startedAt,
            participants: metadata.participants,
            languageCode: metadata.languageCode,
            transcriptTier: transcript == nil ? nil : (metadata.transcriptTier ?? TranscriptTier.local),
            durationSeconds: listing?.durationSeconds,
            summary: summary,
            transcript: transcript,
            metadata: metadata,
            speakerNames: store.loadSpeakerMap(in: dir)?.names ?? [:]
        )
    }

    /// `kleoth://meeting/<id>`: opens History on this meeting.
    public var link: String { AfterMeetingLink.url(forMeetingId: id) }
}

/// The `kleoth://meeting/<id>` verb (design §9).
public enum AfterMeetingLink {
    public static let scheme = "kleoth"
    public static let host = "meeting"

    public static func url(forMeetingId id: String) -> String {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
        return "\(scheme)://\(host)/\(encoded)"
    }

    /// The meeting id a `kleoth://meeting/<id>` URL names, or nil: a single
    /// plain folder name (no `/`, not `.`/`..`, no leading dot, no control
    /// characters). The app still checks it is a folder in the meetings folder.
    public static func meetingId(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == host else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 1 else { return nil }
        let id = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"),
              !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return id
    }
}
