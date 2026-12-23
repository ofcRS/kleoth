import KleothCore
import SwiftUI

/// Settings → Dictation.
struct SettingsDictationPage: View {
    private let models: SettingsModels
    /// OpenRouter's model.
    @Binding private var dictationModel: String
    /// The model of any other AI.
    @Binding private var providerModel: String
    @Binding private var dictionaryText: String
    @Binding private var elevenLabsKey: String
    private let save: SettingsSave

    init(
        models: SettingsModels, dictationModel: Binding<String>, providerModel: Binding<String>,
        dictionaryText: Binding<String>, elevenLabsKey: Binding<String>, save: @escaping SettingsSave
    ) {
        self.models = models
        _dictationModel = dictationModel
        _providerModel = providerModel
        _dictionaryText = dictionaryText
        _elevenLabsKey = elevenLabsKey
        self.save = save
    }

    var body: some View {
        SettingsDictationSection(
            dictationModel: $dictationModel, availableModels: models.catalog,
            modelRow: models.row, providerModel: $providerModel, serverModels: models.server)
        SettingsDictionarySection(text: $dictionaryText)
    }
}
