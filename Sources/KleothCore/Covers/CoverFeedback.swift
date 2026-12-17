import Foundation

/// What the owner said about one cover (covers looks and rating design §4.2).
/// It belongs to the picture it was given for, not to the meeting's current
/// one: the look and what the picture showed are copied in, so the entry stays
/// useful after New Cover.
public struct CoverRating: Codable, Sendable, Equatable {
    /// A comment longer than this is cut when it is saved.
    public static let maxCommentCharacters = 500

    /// The cover's `created_at`, which names it.
    public var coverCreatedAt: String
    /// The cover's `CoverStyle` raw value.
    public var style: String?
    public var subject: String?
    public var hero: String?
    public var look: String?
    /// 1–5; nil for a cover whose question was put away with Not now.
    public var stars: Int?
    public var liked: String?
    public var disliked: String?
    public var ratedAt: String?
    /// When Not now was clicked.
    public var dismissedAt: String?

    /// An unrated entry for a drawn cover.
    public init(of record: CoverRecord) {
        coverCreatedAt = record.createdAt
        style = record.style
        subject = record.mainSubject
        hero = record.hero
        look = record.look
    }

    /// The look, when it is one of today's.
    public var coverStyle: CoverStyle? { style.flatMap(CoverStyle.init(rawValue:)) }

    public var hasComment: Bool { liked != nil || disliked != nil }

    /// One or two stars, or anything under "What don't you like?".
    public var isDisliked: Bool { stars.map { $0 <= 2 } == true || disliked != nil }

    /// Stars inside 1–5 and comments trimmed, cut and never blank.
    func tidied() -> CoverRating {
        var copy = self
        copy.stars = stars.map { min(5, max(1, $0)) }
        copy.liked = Self.comment(liked)
        copy.disliked = Self.comment(disliked)
        return copy
    }

    private static func comment(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxCommentCharacters))
    }
}

public enum CoverFeedbackError: Error, LocalizedError, Equatable {
    /// `cover-feedback.json` is there but can't be read: it may hold ratings,
    /// so nothing is written over it.
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadable(reason): return "cover-feedback.json can't be read: \(reason)"
        }
    }
}

/// Reads and writes `cover-feedback.json` in a meeting folder. Reading is
/// tolerant: an entry that doesn't decode is skipped. Writing touches one
/// cover's entry and only the fields Kleoth knows; everything else in the
/// file is written back as it was.
public struct CoverFeedbackStore: Sendable {
    public static let fileName = "cover-feedback.json"
    static let version = 1
    private static let maxBytes = 4 << 20

    public init() {}

    // MARK: - Reading

    /// Every entry, in the file's order (oldest cover first).
    public func ratings(in meetingDir: URL) -> [CoverRating] {
        guard let data = MeetingFiles.read(url(in: meetingDir), maxBytes: Self.maxBytes),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = object["ratings"] as? [Any] else { return [] }
        return entries.compactMap(Self.rating)
    }

    /// What was said about this very cover, by its `created_at`.
    public func rating(of record: CoverRecord, in meetingDir: URL) -> CoverRating? {
        ratings(in: meetingDir).last { $0.coverCreatedAt == record.createdAt }
    }

    private static func rating(_ entry: Any) -> CoverRating? {
        guard let object = entry as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: object),
              var rating = try? MeetingStore.makeDecoder().decode(CoverRating.self, from: data) else { return nil }
        // Edited by hand to 0 or 9: not a rating, rather than the nearest one.
        if let stars = rating.stars, !(1...5).contains(stars) { rating.stars = nil }
        return rating
    }

    // MARK: - Writing

    /// Writes one cover's entry, replacing an earlier one for the same cover.
    /// Never creates the meeting folder. A file that isn't a feedback file
    /// (not JSON, or no list under `ratings`) is moved aside first; one that
    /// can't be read stops the save.
    public func save(_ rating: CoverRating, in meetingDir: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: meetingDir.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw CoverStoreError.meetingFolderMissing(meetingDir) }
        let url = url(in: meetingDir)
        var file = try existing(at: url)
        var entries = file["ratings"] as? [Any] ?? []

        let encoded = try MeetingStore.makeEncoder().encode(rating.tidied())
        let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
        let index = entries.lastIndex {
            ($0 as? [String: Any])?["cover_created_at"] as? String == rating.coverCreatedAt
        }
        var entry = index.flatMap { entries[$0] as? [String: Any] } ?? [:]
        for key in Self.knownKeys { entry[key] = fields[key] }
        if let index { entries[index] = entry } else { entries.append(entry) }

        file["version"] = file["version"] ?? Self.version
        file["ratings"] = entries
        let data = try JSONSerialization.data(
            withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    private static let knownKeys = [
        "cover_created_at", "style", "subject", "hero", "look", "stars", "liked", "disliked", "rated_at", "dismissed_at",
    ]

    private func existing(at url: URL) throws -> [String: Any] {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return [:] }
        guard MeetingFiles.isRegularFile(url) else { throw CoverFeedbackError.unreadable("it is not a regular file") }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CoverFeedbackError.unreadable(error.localizedDescription)
        }
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           object["ratings"] == nil || object["ratings"] is [Any] {
            return object
        }
        let aside = url.deletingPathExtension()
            .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try FileManager.default.moveItem(at: url, to: aside)
        return [:]
    }

    private func url(in meetingDir: URL) -> URL { meetingDir.appendingPathComponent(Self.fileName) }
}

/// What the meeting page's rating row shows (covers looks and rating §4.1).
public enum CoverRatingState: Sendable, Equatable {
    /// Nothing to rate: no cover drawn by this version, or a picture of the user's.
    case none
    /// Drawn, and nobody has said anything yet.
    case ask(CoverRecord)
    /// Not now: hidden until the menu's Rate This Cover…
    case dismissed(CoverRecord)
    case rated(CoverRecord, CoverRating)

    /// The cover the state is about; nil for `.none`.
    public var record: CoverRecord? {
        switch self {
        case .none: return nil
        case .ask(let record), .dismissed(let record), .rated(let record, _): return record
        }
    }

    public static func of(
        meetingDir: URL, covers: CoverStore = .init(), feedback: CoverFeedbackStore = .init()
    ) -> CoverRatingState {
        of(record: covers.record(in: meetingDir), meetingDir: meetingDir, covers: covers, feedback: feedback)
    }

    /// The state for `record`, the meeting's `cover.json` as already read: the
    /// caller keeps it with the state (`CoverRatingCache`).
    public static func of(
        record: CoverRecord?, meetingDir: URL, covers: CoverStore = .init(), feedback: CoverFeedbackStore = .init()
    ) -> CoverRatingState {
        guard let record, record.state == .drawn, record.coverStyle != nil,
              covers.imageURL(in: meetingDir)?.lastPathComponent == CoverStore.imageFileName else { return .none }
        guard let rating = feedback.rating(of: record, in: meetingDir) else { return .ask(record) }
        if rating.stars != nil { return .rated(record, rating) }
        return rating.dismissedAt == nil ? .ask(record) : .dismissed(record)
    }
}
