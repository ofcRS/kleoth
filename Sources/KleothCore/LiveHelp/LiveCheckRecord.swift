import Foundation

/// `live-help.json` in the meeting folder (design §3.9, §11): every press,
/// the preparation and every background chunk, for evaluating the feature
/// later. Private local data, like the transcript.
/// Stored snake_case through `convert{To,From}SnakeCase`, so no stored
/// property name holds an acronym.
public struct LiveCheckLog: Codable, Sendable, Equatable {
    /// Every T3 thread this meeting's checks reached, oldest first. Usually
    /// one; a new one is added (never written over) when the connection
    /// settings changed mid-meeting or the agent stopped to ask the user
    /// something (design §3.4).
    public var threads: [String]
    public var checks: [LiveCheckEntry]

    public init(threads: [String] = [], checks: [LiveCheckEntry] = []) {
        self.threads = threads
        self.checks = checks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threads = try container.decodeIfPresent([String].self, forKey: .threads) ?? []
        checks = try container.decodeIfPresent([LiveCheckEntry].self, forKey: .checks) ?? []
    }
}

/// One press, the preparation, or one background chunk (`kind`).
public struct LiveCheckEntry: Codable, Sendable, Equatable {
    /// `press`, `preparation` or `chunk` (§11). Absent in files from before
    /// 0.5.14: those hold presses only.
    public var kind: String?
    /// ISO 8601, when the press began.
    public var askedAt: String
    /// 1 = the press that started the thread.
    public var number: Int
    /// The audio transcribed, meeting clock (seconds since the recording started).
    public var windowStart: Double
    public var windowEnd: Double
    /// Words before this were sent by an earlier press.
    public var newFrom: Double
    /// Audio seconds sent to Scribe (both lanes, as billed).
    public var audioSeconds: Double
    /// The Scribe charge at the list price (shown only in Settings → Usage, as elsewhere).
    public var transcriptionCost: Double?
    public var transcriptionSeconds: Double?
    /// Characters of the message sent to the thread; 0 when none was sent.
    public var charactersSent: Int
    public var agentSeconds: Double?
    /// ssh's exit status (t3's, passed through); nil when nothing ran.
    public var exitStatus: Int?
    /// `answered`, `cancelled`, or why not: `transcription_failed`,
    /// `unreachable`, `not_installed`, `refused`, `run_failed`, `waiting`,
    /// `unreadable`, `timed_out`. A chunk: `transcribed`, `silent` (no Scribe
    /// call), `transcription_failed`, or `superseded`/`cancelled` (a press
    /// took its span over while Scribe worked). A preparation that came back after a
    /// press stopped waiting for it, or on another connection: `answered`, its
    /// thread kept out of the meeting's use (`superseded` in `error`).
    public var outcome: String
    public var error: String?
    /// The agent's reply, whole.
    public var answer: String?
    /// This press started the thread.
    public var startedThread: Bool
    /// A Retry of the previous press.
    public var isRetry: Bool
    /// The thread this press went to, when it reached one.
    public var threadId: String?
    /// The thread was found by its title (`thread list`) after a start whose
    /// id never came back (closed, or past the deadline).
    public var adoptedThread: Bool?
    /// With background transcription: the meeting clock up to which Kleoth
    /// held the meeting's text after this chunk or press.
    public var heardThrough: Double?
    /// Transcript lines the message carried.
    public var linesSent: Int?
    /// The oldest lines were left out to fit T3's limit: those before this
    /// moment (meeting clock).
    public var cutBefore: Double?
    /// Seconds of the meeting that were never transcribed (Scribe failed
    /// longer than the ring holds), new with this chunk or press.
    public var gapSeconds: Double?

    public enum Kind {
        public static let press = "press"
        public static let preparation = "preparation"
        public static let chunk = "chunk"
    }

    public init(
        askedAt: String, number: Int, windowStart: Double, windowEnd: Double, newFrom: Double,
        audioSeconds: Double, transcriptionCost: Double?, transcriptionSeconds: Double?, charactersSent: Int,
        agentSeconds: Double?, exitStatus: Int?, outcome: String, error: String?, answer: String?,
        startedThread: Bool, isRetry: Bool, threadId: String? = nil, adoptedThread: Bool? = nil,
        kind: String? = Kind.press
    ) {
        self.kind = kind
        self.threadId = threadId
        self.adoptedThread = adoptedThread
        self.askedAt = askedAt
        self.number = number
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.newFrom = newFrom
        self.audioSeconds = audioSeconds
        self.transcriptionCost = transcriptionCost
        self.transcriptionSeconds = transcriptionSeconds
        self.charactersSent = charactersSent
        self.agentSeconds = agentSeconds
        self.exitStatus = exitStatus
        self.outcome = outcome
        self.error = error
        self.answer = answer
        self.startedThread = startedThread
        self.isRetry = isRetry
    }
}

/// Reads and appends `live-help.json`. Each append rewrites the file
/// atomically; a file that can't be read is set aside, never overwritten.
public struct LiveCheckRecordStore: Sendable {
    public static let fileName = "live-help.json"
    public let url: URL

    public init(meetingDir: URL) {
        url = meetingDir.appendingPathComponent(Self.fileName)
    }

    public func load() -> LiveCheckLog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(LiveCheckLog.self, from: data)
    }

    /// Adds `entry`, and its thread to `threads` when it is a new one.
    public func append(_ entry: LiveCheckEntry) throws {
        var log: LiveCheckLog
        if FileManager.default.fileExists(atPath: url.path) {
            if let existing = load() {
                log = existing
            } else {
                // Unreadable: keep it for a human, start a fresh one.
                let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: url, to: aside)
                log = LiveCheckLog()
            }
        } else {
            log = LiveCheckLog()
        }
        if let thread = entry.threadId, !log.threads.contains(thread) { log.threads.append(thread) }
        log.checks.append(entry)
        let data = try Self.encoder.encode(log)
        try data.write(to: url, options: .atomic)
    }

    /// The Scribe charge for `audioSeconds` at the list price.
    public static func cost(audioSeconds: Double) -> Double {
        audioSeconds / 3600 * TranscriptTier.scribeUSDPerHour
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// ISO 8601 with the local offset, as `meta.json`'s `started_at`.
    public static func timestamp(_ date: Date, in zone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
