import AppKit
import KleothCore
import SwiftUI

/// Settings → Dictation: the opt-in switch, what it needs, the clean-up model,
/// and whether the field dictated into is read.
///
/// Reaches the controller through `@EnvironmentObject` only — never
/// `DictationController.shared`. Reading a `@Published` through a plain static
/// does not subscribe the view, so the live trust state would never refresh.
struct SettingsDictationPage: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController

    private let models: SettingsModels
    /// OpenRouter's model.
    @Binding private var dictationModel: String
    /// The model of any other AI.
    @Binding private var providerModel: String
    @Binding private var dictionaryText: String
    @Binding private var elevenLabsKey: String
    private let save: SettingsSave

    /// Transient acknowledgement for "Reset pill position" — see `resetPillPosition()`.
    @State private var didResetPillPosition = false
    @State private var pillResetTask: Task<Void, Never>?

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
        Section {
            SettingsToggle(
                "Hold fn and shift to dictate",
                line: SettingsText.dictation(
                    ai: controller.aiInUse(.dictation), localServer: controller.settings.providerSettings.localServerURL),
                isOn: enabledBinding,
                help: SettingsHelpPopover(about: "Hold fn and shift to dictate", text: SettingsHelp.dictation(folder: folder)))
                // Access can be given or taken back in System Settings while this
                // window is open, and macOS says nothing about it.
                .task {
                    while !Task.isCancelled {
                        dictation.refreshTrust()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }

            if let hint = readiness.hint {
                SettingsHint(hint, button: controller.hasElevenLabsKey ? nil : ("Add Key…", {
                    SettingsRouting.shared.go(to: .aiAndKeys, anchor: .keys)
                }))
            }

            if !dictation.isTrusted {
                SettingsPermissionRow(.accessibility)
            }

            if showsGlobeKeyHint {
                globeKeyHint
            }

            if dictation.isEnabled {
                cleanUpModel

                SettingsToggle(
                    "Also clean up short dictations and chat messages", line: SettingsText.shortDictations,
                    isOn: polishAlwaysBinding)

                SettingsToggle(
                    "Use the text around the cursor", line: SettingsText.textAround(ai: controller.aiInUse(.dictation)),
                    isOn: contextBinding,
                    help: SettingsHelpPopover(about: "Use the text around the cursor", text: SettingsHelp.textAround))

                SettingsSpellingsRow(text: $dictionaryText)
            }
        } header: {
            SettingsSectionTitle("Dictation")
        }

        // Also with dictation off: every meeting shows the pill.
        Section {
            Button(didResetPillPosition ? "Position reset" : "Reset pill position") {
                resetPillPosition()
            }
        } header: {
            SettingsSectionTitle("On the screen")
        }
    }

    /// The model of the AI that cleans up, or the AI's state.
    private var cleanUpModel: some View {
        AIModelControl(title: "Clean-up model", row: models.row, task: .dictation,
                       model: $providerModel, serverModels: models.server) {
            Picker("Clean-up model", selection: $dictationModel) {
                ForEach(pickerModels, id: \.self) { model in
                    Text(modelLabel(model)).tag(model)
                }
            }
            .onChange(of: dictationModel) { _, newValue in
                // Only a pick: the window's load sets the field too.
                guard newValue != dictation.dictationModel else { return }
                dictation.setDictationModel(newValue)
            }
        }
    }

    /// Where the texts are kept, as shown to the user.
    private var folder: String {
        (DictationLogStore(outputDir: controller.settings.outputDir).baseDir.path as NSString).abbreviatingWithTildeInPath
    }

    private var readiness: FeatureReadiness {
        DictationSetup.readiness(isOn: dictation.isEnabled, hasKey: controller.hasElevenLabsKey, isTrusted: dictation.isTrusted)
    }

    // MARK: - Toggle

    /// Turning the toggle ON *is* the intent to grant Accessibility, so the
    /// controller is allowed to fire the system prompt from here. Without an
    /// ElevenLabs key it asks for one first; Cancel leaves dictation off.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { dictation.isEnabled },
            set: { on in
                guard !on || controller.hasElevenLabsKey else {
                    return SettingsRouting.shared.open(ElevenLabsKeySheet { key in
                        elevenLabsKey = key
                        save(.elevenLabsKey)
                        dictation.setEnabled(true)
                    })
                }
                dictation.setEnabled(on)
            }
        )
    }

    private var polishAlwaysBinding: Binding<Bool> {
        Binding(
            get: { dictation.polishAlways },
            set: { dictation.setPolishAlways($0) }
        )
    }

    private var contextBinding: Binding<Bool> {
        Binding(
            get: { dictation.contextEnabled },
            set: { dictation.setContextEnabled($0) }
        )
    }

    // MARK: - Globe key

    /// macOS maps the fn/🌐 key to the emoji picker or system dictation by
    /// default, which swallows the chord. `AppleFnUsageType` is 0 only when the
    /// user has already set "Do Nothing"; absent means the default is in force.
    private var showsGlobeKeyHint: Bool {
        guard let value = UserDefaults.standard.object(forKey: "AppleFnUsageType") as? Int else {
            return true
        }
        return value != 0
    }

    private var globeKeyHint: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Image(systemName: "globe")
                .foregroundStyle(KleothPalette.pendingTint)
            Text(SettingsText.fnKey)
                .font(KleothFont.small)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: KleothMetrics.spacingS)
            Button("Keyboard Settings…") { openKeyboardSettings() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func openKeyboardSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Pill position

    /// The controller clears the saved placement and animates the pill home,
    /// but only if the pill is on screen — which it never is while Settings is
    /// open, so the click would otherwise look inert. Same transient
    /// acknowledgement as the Copy buttons (`flashCopied()` in
    /// DictationDetailView): cancel-and-restart, 1.5 s.
    private func resetPillPosition() {
        dictation.resetPillPosition()
        pillResetTask?.cancel()
        didResetPillPosition = true
        pillResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            didResetPillPosition = false
        }
    }

    // MARK: - Model picker

    /// The catalog, guaranteed to contain the current selection even if a
    /// refresh hasn't landed yet (an empty picker would silently reset it).
    /// Former polish defaults (`DictationDefaults.retiredPolishModels`) are not
    /// offered: `setDictationModel` would map the pick straight back.
    private var pickerModels: [String] {
        let offered = models.catalog.filter {
            DictationDefaults.retiredPolishModels[$0] == nil || $0 == dictationModel
        }
        return offered.contains(dictationModel) ? offered : [dictationModel] + offered
    }

    private func modelLabel(_ slug: String) -> String {
        slug == DictationDefaults.polishModel ? "\(slug)  (default)" : slug
    }
}
