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

    public enum Field: String, CaseIterable, Sendable {
        case elevenLabsKey, openRouterKey, outputDir, defaultModel, localServerURL, localServerKey, dictationModel
    }

    public init(
        elevenLabsKey: String = "",
        openRouterKey: String = "",
        outputDir: String = "",
        defaultModel: String = "",
        localServerURL: String = "",
        localServerKey: String = "",
        dictationModel: String = ""
    ) {
        self.elevenLabsKey = elevenLabsKey
        self.openRouterKey = openRouterKey
        self.outputDir = outputDir
        self.defaultModel = defaultModel
        self.localServerURL = localServerURL
        self.localServerKey = localServerKey
        self.dictationModel = dictationModel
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
        }
    }

    /// The fields to write when the window closes: those whose value differs
    /// from what was loaded, compared exactly (a cleared key differs, and is
    /// written as a clear). None when nothing was loaded — the window never
    /// showed the user's values (they could not be read), so it has nothing
    /// of theirs to save.
    public static func changedFields(loaded: SettingsFormValues?, current: SettingsFormValues) -> [Field] {
        guard let loaded else { return [] }
        return Field.allCases.filter { loaded.value(of: $0) != current.value(of: $0) }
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
