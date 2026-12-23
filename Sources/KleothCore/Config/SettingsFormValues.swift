import Foundation

/// The Settings window's free-text fields (and the pickers it commits with
/// them), as the window showed them. Closing the window writes only the
/// fields the user changed since they were loaded: a field nobody touched is
/// never written back, so values held in memory can never replace what the
/// settings item stores (design `docs/plans/2026-12-09-settings-unavailable.md`).
public struct SettingsFormValues: Equatable, Sendable {
    public var elevenLabsKey: String
    public var openRouterKey: String
    public var outputDir: String
    public var defaultModel: String
    public var localServerURL: String
    public var localServerKey: String
    public var dictationModel: String
    public var userName: String
    /// The models of the AIs in use (OpenRouter's are `defaultModel` and
    /// `dictationModel`) and of the cover engine.
    public var summaryModel: Model
    public var cleanUpModel: Model
    public var coverModel: Model

    /// A model field and the AI or cover engine (its raw value) it was filled for.
    public struct Model: Equatable, Sendable {
        public var owner: String
        public var text: String

        public init(owner: String = "", text: String = "") {
            self.owner = owner
            self.text = text
        }
    }

    public enum Field: String, CaseIterable, Sendable {
        case elevenLabsKey, openRouterKey, outputDir, defaultModel, localServerURL, localServerKey, dictationModel
        case userName, summaryModel, cleanUpModel, coverModel
    }

    public init(
        elevenLabsKey: String = "",
        openRouterKey: String = "",
        outputDir: String = "",
        defaultModel: String = "",
        localServerURL: String = "",
        localServerKey: String = "",
        dictationModel: String = "",
        userName: String = "",
        summaryModel: Model = Model(),
        cleanUpModel: Model = Model(),
        coverModel: Model = Model()
    ) {
        self.elevenLabsKey = elevenLabsKey
        self.openRouterKey = openRouterKey
        self.outputDir = outputDir
        self.defaultModel = defaultModel
        self.localServerURL = localServerURL
        self.localServerKey = localServerKey
        self.dictationModel = dictationModel
        self.userName = userName
        self.summaryModel = summaryModel
        self.cleanUpModel = cleanUpModel
        self.coverModel = coverModel
    }

    public func value(of field: Field) -> String {
        switch field {
        case .elevenLabsKey: elevenLabsKey
        case .openRouterKey: openRouterKey
        case .outputDir: outputDir
        case .defaultModel: defaultModel
        case .localServerURL: localServerURL
        case .localServerKey: localServerKey
        case .dictationModel: dictationModel
        case .userName: userName
        case .summaryModel: summaryModel.text
        case .cleanUpModel: cleanUpModel.text
        case .coverModel: coverModel.text
        }
    }

    /// The fields to write when the window closes: those whose value differs
    /// from what was loaded, compared exactly (a cleared key differs, and is
    /// written as a clear), a model trimmed, as it is stored. A model filled
    /// for another AI than the loaded one is no edit. None when nothing was
    /// loaded — the window never showed the user's values (they could not be
    /// read), so it has nothing of theirs to save.
    public static func changedFields(loaded: SettingsFormValues?, current: SettingsFormValues) -> [Field] {
        guard let loaded else { return [] }
        return Field.allCases.filter { field in
            guard let was = loaded.model(field), let now = current.model(field) else {
                return loaded.value(of: field) != current.value(of: field)
            }
            func trimmed(_ model: Model) -> String { model.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return was.owner == now.owner && trimmed(was) != trimmed(now)
        }
    }

    /// Which of `fields` to write, and the baseline after it. A model whose
    /// owner is not the baseline's is no edit: it becomes the baseline. So
    /// commit before the AI changes (what was typed for the old one) and
    /// again once the field shows the new one's model (what is typed next).
    /// No baseline (settings never read): nothing to write, still none.
    public static func commit(
        _ fields: [Field] = Field.allCases, current: SettingsFormValues, baseline: SettingsFormValues?
    ) -> (write: [Field], baseline: SettingsFormValues?) {
        guard let baseline else { return ([], nil) }
        let write = changedFields(loaded: baseline, current: current).filter(fields.contains)
        let otherOwner = fields.filter { baseline.model($0)?.owner != current.model($0)?.owner }
        var next = baseline
        for field in write + otherOwner { next.copy(field, from: current) }
        return (write, next)
    }

    /// The baseline after `field` was saved on its own (Return, Choose…):
    /// that field's baseline becomes what was saved, so closing the window
    /// writes it again only if it was edited since — back to the value the
    /// window opened with included. nil stays nil (nothing loaded).
    public static func submitted(_ field: Field, current: SettingsFormValues, baseline: SettingsFormValues?) -> SettingsFormValues? {
        guard var next = baseline else { return nil }
        next.copy(field, from: current)
        return next
    }

    /// The model a field holds; nil for every other field.
    private func model(_ field: Field) -> Model? {
        switch field {
        case .summaryModel: summaryModel
        case .cleanUpModel: cleanUpModel
        case .coverModel: coverModel
        default: nil
        }
    }

    private mutating func copy(_ field: Field, from other: SettingsFormValues) {
        switch field {
        case .elevenLabsKey: elevenLabsKey = other.elevenLabsKey
        case .openRouterKey: openRouterKey = other.openRouterKey
        case .outputDir: outputDir = other.outputDir
        case .defaultModel: defaultModel = other.defaultModel
        case .localServerURL: localServerURL = other.localServerURL
        case .localServerKey: localServerKey = other.localServerKey
        case .dictationModel: dictationModel = other.dictationModel
        case .userName: userName = other.userName
        case .summaryModel: summaryModel = other.summaryModel
        case .cleanUpModel: cleanUpModel = other.cleanUpModel
        case .coverModel: coverModel = other.coverModel
        }
    }
}

public extension ProviderSettings {
    /// The `ai_models` value after one model is set, merged into the
    /// FRESHEST stored map: `stored` is the settings item's current
    /// `ai_models` (nil or empty when it holds none, then `nothingStored`,
    /// `config.json`'s map, is the base — what the app showed). Only the one
    /// entry changes; every other provider's and task's model is kept as
    /// stored, never replaced by a map held in memory.
    static func modelsJSON(
        stored: String?,
        nothingStored: [AIProvider: [AIProvider.Task: String]],
        settingModel model: String,
        for task: AIProvider.Task,
        on provider: AIProvider
    ) -> String {
        let base = stored.flatMap { $0.isEmpty ? nil : $0 }.map(parseModels) ?? nothingStored
        return ProviderSettings(models: base).settingModel(model, for: task, on: provider).modelsJSON
    }
}

public extension CoverSettings {
    /// The `cover_models` value after one engine's model is set, merged into
    /// the freshest stored map (`ProviderSettings.modelsJSON(stored:…)`'s rule).
    static func modelsJSON(
        stored: String?,
        nothingStored: [CoverEngine: String],
        settingModel model: String,
        for engine: CoverEngine
    ) -> String {
        let base = stored.flatMap { $0.isEmpty ? nil : $0 }.map(parseModels) ?? nothingStored
        return CoverSettings(models: base).settingModel(model, for: engine).modelsJSON
    }
}
