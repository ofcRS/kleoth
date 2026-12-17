import Foundation

/// One thing a many-topic cover shows: what the meeting dealt with, how much of
/// it that took, what stands for it in the picture, and its keyword.
public struct CoverTopic: Codable, Sendable, Equatable {
    public var topic: String
    /// Percent of the meeting, as the scene step estimated it.
    public var share: Int?
    public var icon: String
    /// The word lettered beside the icon; nil unless the look letters words.
    public var word: String?

    public init(topic: String, share: Int? = nil, icon: String, word: String? = nil) {
        self.topic = topic
        self.share = share
        self.icon = icon
        self.word = word
    }
}

/// What `cover.json` says about a meeting's cover (design doc 2026-09-24 §4.1).
/// The record, not the picture, decides whether a cover is drawn automatically:
/// any record — even `removed` or `skipped` — means the meeting has been
/// decided on, while a picture with no record is one the user dropped in.
///
/// Encoded with `MeetingStore.makeEncoder()` / `makeDecoder()`. There are no
/// custom `CodingKeys`: every property name is acronym-free, so the snake_case
/// strategies round-trip it (`sceneProvider` ↔ `scene_provider`). A new
/// property is optional, so every older file still decodes.
public struct CoverRecord: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// A picture was drawn and installed as `cover.jpg`.
        case drawn
        /// The scene step judged the meeting personal; no image call was made.
        case skipped
        /// The user removed the cover; nothing is drawn automatically again.
        case removed
    }

    public var state: State
    /// Why a cover was skipped: `"sensitive"`.
    public var reason: String?
    /// The `CoverEngine` raw value that drew the picture.
    public var engine: String?
    /// The image model, as sent (empty for Codex, which uses its own tool).
    public var model: String?
    /// The `CoverStyle` raw value the picture was drawn in. A plain string: a
    /// cover from Kleoth ≤ 0.8 names a style that no longer exists.
    public var style: String?
    /// Exactly the scene that was sent to the image model (the History tooltip).
    public var scene: String?
    /// The `AIProvider` raw value that wrote the scene.
    public var sceneProvider: String?
    public var sceneModel: String?
    /// ISO-8601 with time (`CoverRecord.timestamp`); the Usage tally's window
    /// reads it, and `cover-feedback.json` names the cover by it.
    public var createdAt: String
    /// USD as reported (image + scene); nil = free or unreported (Codex, a local server).
    public var cost: Double?
    /// Wall clock of the image call, for diagnostics.
    public var seconds: Double?
    /// What the picture shows, in the scene step's words, with participants'
    /// names taken out: told to the next covers so they differ, and copied
    /// into the owner's rating. `subject` is the one topic of a one-topic
    /// look, `topics` (main one first) and `stage` a many-topic look's.
    public var subject: String?
    public var topics: [CoverTopic]?
    public var stage: String?
    public var hero: String?
    /// The medium, light and colours, exactly as sent to the image model.
    public var look: String?
    /// The film poster's title word.
    public var word: String?

    public init(
        state: State,
        reason: String? = nil,
        engine: String? = nil,
        model: String? = nil,
        style: String? = nil,
        scene: String? = nil,
        sceneProvider: String? = nil,
        sceneModel: String? = nil,
        createdAt: String,
        cost: Double? = nil,
        seconds: Double? = nil,
        subject: String? = nil,
        topics: [CoverTopic]? = nil,
        stage: String? = nil,
        hero: String? = nil,
        look: String? = nil,
        word: String? = nil
    ) {
        self.state = state
        self.reason = reason
        self.engine = engine
        self.model = model
        self.style = style
        self.scene = scene
        self.sceneProvider = sceneProvider
        self.sceneModel = sceneModel
        self.createdAt = createdAt
        self.cost = cost
        self.seconds = seconds
        self.subject = subject
        self.topics = topics
        self.stage = stage
        self.hero = hero
        self.look = look
        self.word = word
    }

    /// The look, when it is one of today's.
    public var coverStyle: CoverStyle? { style.flatMap(CoverStyle.init(rawValue:)) }

    /// The one matter in the centre, for either kind of look.
    public var mainSubject: String? { subject ?? topics?.first?.topic }

    /// What the picture shows and what each thing in it stands for, a line
    /// each: the cover's tooltip. A cover from Kleoth ≤ 0.8 has only its scene.
    public var legend: String? {
        guard let hero else { return scene }
        guard let main = mainSubject else { return hero }
        return (["\(main): \(hero)"] + (topics ?? []).dropFirst().map { "\($0.topic): \($0.icon)" })
            .joined(separator: "\n")
    }

    /// The canonical `createdAt` stamp: ISO-8601 with time, in UTC, whole seconds.
    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// The parsed `createdAt`, or nil when it isn't the `timestamp` format (a
    /// hand-edited file); such a record falls outside every Usage window.
    public var createdDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: createdAt)
    }
}
