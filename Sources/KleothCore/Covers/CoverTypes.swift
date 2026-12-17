import Foundation

/// The look of a meeting cover (covers looks and rating design §2). The raw
/// value is the stored id: `cover_style`, `cover.json`'s `style`, `--style`.
/// What each one asks of the scene step and of the image engine is in
/// `CoverScenePrompts` and `CoverPrompt`.
public enum CoverStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    /// One impossible object or scene, a different artist every time.
    case freeHand = "free-hand"
    /// The main topic in a centre square, two to four smaller pieces beside it.
    case oneSet = "one-set"
    /// The same set, with each topic's word lettered on its piece.
    case oneSetWords = "one-set-words"
    /// One event in which the other topics act on the main one.
    case oneStory = "one-story"
    /// One icon and one title word, printed as a film poster.
    case filmPoster = "film-poster"
    /// The subject at giant scale in a real place, real logos allowed.
    case brandWorld = "brand-world"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .freeHand: return "Free hand"
        case .oneSet: return "One set"
        case .oneSetWords: return "One set with words"
        case .oneStory: return "One story"
        case .filmPoster: return "Film poster"
        case .brandWorld: return "Brand world"
        }
    }

    /// Whether the look shows several of the meeting's topics or only the main one.
    public var showsSeveralTopics: Bool {
        switch self {
        case .oneSet, .oneSetWords, .oneStory: return true
        case .freeHand, .filmPoster, .brandWorld: return false
        }
    }

    /// The look as far as neighbours go: One set with words is One set with
    /// words on it, so a set never follows a set (design §11). Ratings stay
    /// per look.
    public var family: CoverStyle { self == .oneSetWords ? .oneSet : self }

    /// A look by its id or its name as Settings shows it, in any case, with
    /// spaces, hyphens or underscores: "One set with words", "film_poster".
    public init?(named name: String) {
        func key(_ text: String) -> String {
            text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" }).joined(separator: "-")
        }
        let wanted = key(name)
        guard let style = Self.allCases.first(where: { key($0.rawValue) == wanted || key($0.displayName) == wanted })
        else { return nil }
        self = style
    }

    /// The name of the style in a `cover.json`, the four of Kleoth ≤ 0.8
    /// included: they are no longer drawn, but their covers still show.
    public static func displayName(forStored raw: String) -> String {
        if let style = CoverStyle(rawValue: raw) { return style.displayName }
        switch raw {
        case "animation": return "Animation"
        case "illustration": return "Illustration"
        case "sketch": return "Sketch"
        case "clay": return "Clay"
        default: return raw
        }
    }
}

/// Which look a cover job asks for. `CoverDrawing.Request.style` is a plain
/// optional, where nil means Random. That can't also mean "whatever Settings
/// says", and New Cover ▸ needs both: its Random is an explicit pick that beats
/// a look pinned in Settings, while Draw Cover, Try Again and the automatic
/// hook follow Settings. It lives in core, beside `CoverStyle`, so the mapping
/// is tested.
public enum CoverStyleChoice: Sendable, Equatable {
    /// The Look setting at the time the job runs (nil there = Random).
    case settings
    /// Random, whatever Settings says.
    case random
    /// This look, whatever Settings says.
    case fixed(CoverStyle)

    /// `CoverDrawing.Request.style` for this choice, given the Look setting.
    public func style(settingsStyle: CoverStyle?) -> CoverStyle? {
        switch self {
        case .settings: return settingsStyle
        case .random: return nil
        case .fixed(let style): return style
        }
    }
}

/// What draws the picture. The raw values are `AIProvider`'s, so a cover's
/// `engine` in `cover.json` reads the same as a summary's `summary_provider`.
public enum CoverEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    case localServer = "local"
    case codex = "codex"
    case openRouter = "openrouter"

    public var id: String { rawValue }

    /// `cover_engine`'s value for Off. Written explicitly, never as an empty
    /// string: an empty Keychain write deletes the key.
    public static let offValue = "off"

    public var displayName: String {
        switch self {
        case .localServer: return "Local server"
        case .codex: return "Codex"
        case .openRouter: return "OpenRouter"
        }
    }

    /// The image model used when `cover_models` names none. Empty for Codex:
    /// it draws with its own built-in image tool and takes no model.
    public var defaultModel: String {
        switch self {
        case .localServer: return "x/flux2-klein"
        case .codex: return ""
        case .openRouter: return "google/gemini-3.1-flash-lite-image"
        }
    }

    /// Seconds one image attempt may take. The local server's allows for a
    /// cold load of a 5.7 GB model; Codex spends about a minute per picture.
    public var budget: TimeInterval {
        switch self {
        case .localServer: return 300
        case .codex: return 240
        case .openRouter: return 90
        }
    }

    /// Extra attempts after a transient failure (timeout, network, 408/429/5xx).
    /// The HTTP engines get one; Codex runs a single attempt (design doc §3.4).
    public var retries: Int {
        switch self {
        case .localServer, .openRouter: return 1
        case .codex: return 0
        }
    }

    /// Whether Settings shows an image-model field for this engine.
    public var takesModel: Bool { self != .codex }
}

/// The user's cover choices, parsed from the flat string config (`config.json`
/// for the CLI, the Keychain overlay in the app), as `ProviderSettings` is.
public struct CoverSettings: Sendable, Equatable {
    /// `cover_engine`; nil = Off, the default — every engine spends money,
    /// plan quota or GPU memory, so picking one is the opt-in.
    public var engine: CoverEngine?
    /// `cover_automatic`: draw right after a summary is saved. On unless the
    /// stored value is exactly `"false"`.
    public var automatic: Bool
    /// `cover_style`; nil = Random (`CoverStylePicker`).
    public var style: CoverStyle?
    /// `cover_models`: per-engine image-model overrides. Absent → `engine.defaultModel`.
    public var models: [CoverEngine: String]

    public init(
        engine: CoverEngine? = nil,
        automatic: Bool = true,
        style: CoverStyle? = nil,
        models: [CoverEngine: String] = [:]
    ) {
        self.engine = engine
        self.automatic = automatic
        self.style = style
        self.models = models
    }

    // MARK: - Parsing

    /// The `cover_style` value of Random.
    public static let randomStyleValue = "random"

    /// Garbage never fails a load: an unknown engine reads as Off, an unknown
    /// style — the four of Kleoth ≤ 0.8 and its `auto` included — as Random, an
    /// undecodable `cover_models` as no overrides.
    public static func load(config: [String: String]) -> CoverSettings {
        var settings = CoverSettings()
        if let raw = config["cover_engine"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            settings.engine = CoverEngine(rawValue: raw)          // "off", "", unknown → nil
        }
        settings.automatic = config["cover_automatic"] != "false"   // anything but "false" is on
        if let raw = config["cover_style"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            settings.style = CoverStyle(rawValue: raw)            // "random", "auto", "sketch", unknown → nil
        }
        settings.models = parseModels(config["cover_models"])
        return settings
    }

    /// Decodes the `cover_models` blob leniently: unknown engines, engines that
    /// take no model (Codex — the key holds `local` and `openrouter` only, §4.5)
    /// and empty values are dropped; anything undecodable yields an empty map.
    public static func parseModels(_ json: String?) -> [CoverEngine: String] {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var result: [CoverEngine: String] = [:]
        for (engineKey, value) in object {
            if let engine = CoverEngine(rawValue: engineKey), engine.takesModel,
               let model = value as? String, !model.isEmpty {
                result[engine] = model
            }
        }
        return result
    }

    // MARK: - Models

    /// The image model to ask `engine` for: the stored override, else the
    /// engine's default.
    public func model(for engine: CoverEngine) -> String {
        if let stored = models[engine], !stored.isEmpty { return stored }
        return engine.defaultModel
    }

    /// A copy with one override set; the model is trimmed, and an empty one —
    /// or the engine's own default, retyped from the field's placeholder —
    /// removes the override. A pinned copy of the default would otherwise
    /// shadow a later change of `defaultModel`, and the user never picked it.
    public func settingModel(_ model: String, for engine: CoverEngine) -> CoverSettings {
        var copy = self
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.models[engine] = trimmed.isEmpty || trimmed == engine.defaultModel ? nil : trimmed
        return copy
    }

    // MARK: - Storage

    /// The `cover_models` blob to persist. Keys sorted so the value is stable;
    /// slashes deliberately left unescaped (`.withoutEscapingSlashes`), unlike
    /// `ProviderSettings.modelsJSON`, because every model id has one
    /// (`x/flux2-klein`) and users hand-edit this value in `config.json`. Both
    /// forms decode the same.
    public var modelsJSON: String {
        let object = Dictionary(uniqueKeysWithValues: models.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The `cover_engine` value to persist: never empty (see `CoverEngine.offValue`).
    public var engineStorageValue: String { engine?.rawValue ?? CoverEngine.offValue }

    /// The `cover_style` value to persist; Random is written as `"random"`.
    public var styleStorageValue: String { style?.rawValue ?? Self.randomStyleValue }
}
