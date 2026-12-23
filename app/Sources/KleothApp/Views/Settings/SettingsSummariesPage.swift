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
        writerSection
        Section {
            SettingsPersonalContextRows()
            SettingsSpellingsRow(text: $dictionaryText)
        } header: {
            SettingsSectionTitle("What it knows")
        }
        SettingsCoversSection(
            coverEngine: $coverEngine, coverAutomatic: $coverAutomatic, coverStyle: $coverStyle, coverModel: $coverModel)
            .id(SettingsAnchor.covers)
    }

    /// The AI in use, which AI and Keys sets, and its model.
    private var writerSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingS) {
                    Text(writer)
                        .foregroundStyle(.secondary)
                    Button("Change…") { SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider) }
                        .accessibilityLabel("Change who writes summaries")
                }
            } label: {
                SettingsRowLabel("Written by", SettingsText.summaryModel(controller.aiInUse(.summary)))
            }
            AIModelControl(title: "Model", row: models.row, task: .summary,
                           model: $providerModel, serverModels: models.server) {
                LabeledContent("Model") {
                    HStack(spacing: KleothMetrics.spacingS) {
                        if models.isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        }
                        SettingsRefreshButton(
                            label: "Refresh model list", help: "Refresh the model list from OpenRouter", action: refreshModels)
                            .disabled(models.isRefreshing)
                        Picker("Model", selection: $selectedModel) {
                            ForEach(models.catalog, id: \.self) { model in
                                Text(model == ModelCatalog.defaultModel ? "\(model)  (default)" : model).tag(model)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .onChange(of: selectedModel) { _, newValue in
                            guard newValue != controller.settings.defaultModel else { return }
                            controller.updateDefaultModel(newValue)
                        }
                    }
                }
            }
        } header: {
            SettingsSectionTitle("Who writes")
        }
    }

    private var writer: String {
        switch models.row {
        case .model(let provider), .notUsable(let provider, _): provider.displayName
        case .notSetUp: "None"
        case .checking: "…"
        }
    }
}

/// Names and spellings: how many, and the list in a sheet, which says who gets
/// it. On two pages: Summaries and Dictation.
struct SettingsSpellingsRow: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController

    /// Owned by `SettingsView`, which writes what is still pending when the
    /// page changes or the window closes.
    @Binding var text: String

    var body: some View {
        LabeledContent {
            Button("Edit…") { SettingsRouting.shared.open(SpellingsSheet(text: $text, readers: readers)) }
                .accessibilityLabel("Edit names and spellings")
        } label: {
            SettingsRowLabel("Names and spellings", count)
        }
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
