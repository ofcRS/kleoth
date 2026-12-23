import SwiftUI
import AppKit
import KleothCore

/// Settings → Dictation: the opt-in switch, the Accessibility access it needs,
/// the clean-up model, and whether the field dictated into is read.
///
/// Reaches the controller through `@EnvironmentObject` only — never
/// `DictationController.shared`. Reading a `@Published` through a plain static
/// does not subscribe the view, so the live trust state would never refresh.
struct SettingsDictationSection: View {
    @EnvironmentObject private var dictation: DictationController

    /// The polish model slug, mirrored in `SettingsView` so `commitAll()` and
    /// the catalog refresh (`keepingAll:`) both see it.
    @Binding var dictationModel: String
    /// The shared, filtered OpenRouter catalog. Already pinned to keep both the
    /// summary default and `dictationModel`, so neither can vanish.
    let availableModels: [String]

    /// The AI dictation polish runs on, or its state.
    let modelRow: AIModelRow
    @Binding var providerModel: String
    let serverModels: [String]

    /// Transient acknowledgement for "Reset pill position" — see `resetPillPosition()`.
    @State private var didResetPillPosition = false
    @State private var pillResetTask: Task<Void, Never>?

    var body: some View {
        Section {
            Toggle("Hold fn and shift to dictate", isOn: enabledBinding)

            LabeledContent("Shortcut") {
                Text(DictationDefaults.hotkeyDescription)
                    .monospaced()
            }
            .help(SettingsText.dictationShortcut)

            SettingsAccessibilityRow()

            if showsGlobeKeyHint {
                globeKeyHint
            }

            AIModelControl(title: "Polish model", row: modelRow, task: .dictation,
                           model: $providerModel, serverModels: serverModels) {
                Picker("Polish model", selection: $dictationModel) {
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

            Toggle("Also clean up short dictations and chat messages", isOn: polishAlwaysBinding)
                .help(SettingsText.shortDictations)

            // The grouped form shows the second line as the toggle's caption.
            Toggle(isOn: contextBinding) {
                Text("Use the text you're dictating into")
                Text("Kleoth reads your selection and the text around the cursor in the field you dictate into, and sends it with your words to the AI provider so the result fits. A selection is rewritten together with what you say. Password fields and password managers are never read.")
            }

            Button(didResetPillPosition ? "Position reset" : "Reset pill position") {
                resetPillPosition()
            }
        } header: {
            Text("Dictation")
        } footer: {
            captionFooter("Hold fn+shift anywhere and speak; release and Kleoth pastes polished text into the app you're in. Double-tap to keep it listening hands-free, or tap ⌘ while holding to switch a dictation that ran long. Audio is uploaded to ElevenLabs to transcribe and the text goes to the AI provider chosen in Settings → AI and Keys to clean up — the audio is deleted right after, and only the text is kept in ~/Kleoth/dictations. \(contextFooter)")
        }
    }

    /// What the field context sends, and to whom (dictation-context design §3.1).
    /// The numbers are read from the constants the reader and the policy use.
    private var contextFooter: String {
        let before = DictationDefaults.contextBeforeCharacters.formatted()
        let after = DictationDefaults.contextAfterCharacters.formatted()
        return "With “Use the text you're dictating into” on, OpenRouter and Claude Code also get the field's selection and up to \(before) characters before the cursor and \(after) after it; other providers get only your words, and a selection then keeps the dictation after it. A selection rewritten with your words is kept with the dictation in History."
    }

    // MARK: - Toggle

    /// Turning the toggle ON *is* the intent to grant Accessibility, so the
    /// controller is allowed to fire the system prompt from here.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { dictation.isEnabled },
            set: { dictation.setEnabled($0) }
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
                .font(.caption)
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
        let offered = availableModels.filter {
            DictationDefaults.retiredPolishModels[$0] == nil || $0 == dictationModel
        }
        return offered.contains(dictationModel) ? offered : [dictationModel] + offered
    }

    private func modelLabel(_ slug: String) -> String {
        slug == DictationDefaults.polishModel ? "\(slug)  (default)" : slug
    }

    private func captionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, KleothMetrics.spacingXS)
    }
}
