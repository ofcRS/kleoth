import KleothCore
import SwiftUI

/// Settings → Summaries: who writes them, what the writer knows, and covers.
struct SettingsSummariesPage: View {
    @EnvironmentObject private var controller: RecordingController

    private let models: SettingsModels
    /// OpenRouter's model.
    @Binding private var selectedModel: String
    /// The model of any other AI.
    @Binding private var providerModel: String
    private let refreshModels: () -> Void
    @Binding private var dictionaryText: String
    @Binding private var coverEngine: String
    @Binding private var coverAutomatic: Bool
    @Binding private var coverStyle: String
    @Binding private var coverModel: String

    init(
        models: SettingsModels, selectedModel: Binding<String>, providerModel: Binding<String>,
        refreshModels: @escaping () -> Void, dictionaryText: Binding<String>,
        coverEngine: Binding<String>, coverAutomatic: Binding<Bool>, coverStyle: Binding<String>, coverModel: Binding<String>
    ) {
        self.models = models
        _selectedModel = selectedModel
        _providerModel = providerModel
        self.refreshModels = refreshModels
        _dictionaryText = dictionaryText
        _coverEngine = coverEngine
        _coverAutomatic = coverAutomatic
        _coverStyle = coverStyle
        _coverModel = coverModel
    }

    var body: some View {
        summarizationSection
        SettingsPersonalContextSection(provider: provider)
        SettingsDictionarySection(text: $dictionaryText)
        SettingsCoversSection(
            coverEngine: $coverEngine, coverAutomatic: $coverAutomatic, coverStyle: $coverStyle, coverModel: $coverModel)
            .id(SettingsAnchor.covers)
    }

    /// The AI that writes the summaries now; nil while there is none that can.
    private var provider: AIProvider? {
        if case .model(let provider) = models.row { return provider }
        return nil
    }

    private var summarizationSection: some View {
        Section {
            AIModelControl(title: "Model", row: models.row, task: .summary,
                           model: $providerModel, serverModels: models.server) {
                Picker("Default model", selection: $selectedModel) {
                    ForEach(models.catalog, id: \.self) { model in
                        Text(model == ModelCatalog.defaultModel ? "\(model)  (default)" : model).tag(model)
                    }
                }
                .onChange(of: selectedModel) { _, newValue in
                    guard newValue != controller.settings.defaultModel else { return }
                    controller.updateDefaultModel(newValue)
                }
            }
        } header: {
            HStack(spacing: KleothMetrics.spacingS) {
                Text("Summarization")
                if models.row == .model(.openRouter) {
                    if models.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    SettingsRefreshButton(
                        label: "Refresh model list", help: "Refresh the model list from OpenRouter", action: refreshModels)
                        .disabled(models.isRefreshing)
                }
            }
        } footer: {
            SettingsFooter(SettingsText.summaryModel(controller.aiInUse(.summary)))
        }
    }
}

/// The personal dictionary as text, one term a line, with the count and who
/// gets it. On two pages: Summaries and Dictation.
struct SettingsDictionarySection: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController

    /// Owned by `SettingsView`, which writes what is still pending when the
    /// page changes or the window closes.
    @Binding var text: String
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                Text("Personal dictionary")
                    .font(.callout)
                TextEditor(text: typed)
                    .font(.callout.monospaced())
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .padding(KleothMetrics.spacingXS)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusControl, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusControl, style: .continuous)
                            .strokeBorder(KleothPalette.hairlineStroke, lineWidth: KleothMetrics.hairline)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(count)
                    Text(SettingsText.namesAndSpellings(readers))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, KleothMetrics.spacingXS)
        }
    }

    /// Saves 0.5 s after the last key: once per key would rewrite
    /// `dictionary.json` a hundred times a line. In the setter, which runs
    /// only for typing: the window's own load must write nothing.
    private var typed: Binding<String> {
        Binding(
            get: { text },
            set: { newValue in
                guard newValue != text else { return }
                text = newValue
                saveTask?.cancel()
                saveTask = Task {
                    try? await Task.sleep(for: .seconds(0.5))
                    guard !Task.isCancelled else { return }
                    dictation.saveDictionaryTerms(PersonalDictionaryStore.parse(text: newValue))
                }
            }
        )
    }

    private var count: String {
        let count = PersonalDictionaryStore.parse(text: text).count
        return count == 1 ? "1 term" : "\(count) terms"
    }

    /// The AIs the terms go to besides ElevenLabs: the one that writes the
    /// summaries, and the one that cleans up dictations while dictation is on.
    private var readers: [AIInUse] {
        [controller.aiInUse(.summary)] + (dictation.isEnabled ? [controller.aiInUse(.dictation)] : [])
    }
}
