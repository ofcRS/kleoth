import SwiftUI
import AppKit
import KleothCore

/// Settings → Dictation: the opt-in toggle, the Accessibility gate, the polish
/// model, whether the field dictated into is read, and the personal dictionary.
///
/// Reaches the controller through `@EnvironmentObject` only — never
/// `DictationController.shared`. Reading a `@Published` through a plain static
/// does not subscribe the view, so the live trust state would never refresh.
///
/// The model slug and the dictionary text are owned by `SettingsView` (passed
/// in as bindings) so its `commitAll()` can flush unsubmitted edits when the
/// window goes away, exactly like the keys and the output folder.
struct SettingsDictationSection: View {
    @EnvironmentObject private var dictation: DictationController

    /// The polish model slug, mirrored in `SettingsView` so `commitAll()` and
    /// the catalog refresh (`keepingAll:`) both see it.
    @Binding var dictationModel: String
    /// The dictionary editor's text, one term per line.
    @Binding var dictionaryText: String
    /// The shared, filtered OpenRouter catalog. Already pinned to keep both the
    /// summary default and `dictationModel`, so neither can vanish.
    let availableModels: [String]

    /// The provider dictation polish resolves to; `.openRouter` renders the
    /// catalog picker below, anything else a `ProviderModelField`.
    let provider: AIProvider
    @Binding var providerModel: String
    let serverModels: [String]

    /// Debounce for the dictionary editor — writing the file on every keystroke
    /// would rewrite `~/.config/kleoth/dictionary.json` a hundred times a line.
    @State private var dictionarySaveTask: Task<Void, Never>?

    /// Transient acknowledgement for "Reset pill position" — see `resetPillPosition()`.
    @State private var didResetPillPosition = false
    @State private var pillResetTask: Task<Void, Never>?

    var body: some View {
        Section {
            Toggle("Enable hold-to-talk dictation", isOn: enabledBinding)
                // Trust can be granted (or revoked) in System Settings while this
                // window is open and macOS posts no notification for it, so poll
                // gently. It rides on the always-present toggle row rather than the
                // Section itself (a `Form` should see an unmodified `Section`), and
                // `.task` cancels the loop when the row goes away.
                .task {
                    while !Task.isCancelled {
                        dictation.refreshTrust()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }

            LabeledContent("Shortcut") {
                Text(DictationDefaults.hotkeyDescription)
                    .monospaced()
            }
            .help("Hold fn+shift and speak. Double-tap for hands-free — or, while holding, tap ⌘ or click the pill to keep going hands-free; tap once to stop. Needs Apple's built-in keyboard — fn is a hardware signal.")

            accessibilityRow

            if showsGlobeKeyHint {
                globeKeyHint
            }

            if provider == .openRouter {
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
            } else {
                ProviderModelField(title: "Polish model", provider: provider, task: .dictation,
                                   model: $providerModel, serverModels: serverModels)
            }

            Toggle("Also clean up short dictations and chat messages", isOn: polishAlwaysBinding)
                .help("Off: anything under \(DictationDefaults.minimumWordsToPolish) words, and every dictation into a messenger, is pasted exactly as transcribed — faster, and no AI call. Longer dictations into editors, AI chats, notes, mail and browsers are still cleaned up and structured.")

            // The grouped form shows the second line as the toggle's caption.
            Toggle(isOn: contextBinding) {
                Text("Use the text you're dictating into")
                Text("Kleoth reads your selection and the text around the cursor in the field you dictate into, and sends it with your words to the AI provider so the result fits. A selection is rewritten together with what you say. Password fields and password managers are never read.")
            }

            dictionaryEditor

            Button(didResetPillPosition ? "Position reset" : "Reset pill position") {
                resetPillPosition()
            }
        } header: {
            Text("Dictation")
        } footer: {
            captionFooter("Hold fn+shift anywhere and speak; release and Kleoth pastes polished text into the app you're in. Double-tap to keep it listening hands-free, or tap ⌘ while holding to switch a dictation that ran long. Audio is uploaded to ElevenLabs to transcribe and the text goes to the AI provider chosen in Settings → Accounts to clean up — the audio is deleted right after, and only the text is kept in ~/Kleoth/dictations. \(contextFooter)")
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

    // MARK: - Accessibility

    @ViewBuilder
    private var accessibilityRow: some View {
        if dictation.isTrusted {
            Label("Accessibility access granted", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(KleothPalette.successTint)
                .labelStyle(.titleAndIcon)
        } else {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                HStack(spacing: KleothMetrics.spacingS) {
                    Text("Kleoth needs Accessibility access to hear the shortcut and paste.")
                        .font(.callout)
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button("Grant…") { dictation.requestAccessibility() }
                    Button("Open System Settings") { AccessibilityPermission.openSystemSettings() }
                }
                Text("If the shortcut stays silent after granting, relaunch Kleoth.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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
            Text("If pressing fn opens the emoji picker or dictation, set *Press 🌐 key to → Do Nothing*.")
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

    // MARK: - Personal dictionary

    private var dictionaryEditor: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            Text("Personal dictionary")
                .font(.callout)
            TextEditor(text: $dictionaryText)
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
            Text(dictionaryCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, KleothMetrics.spacingXS)
        .onChange(of: dictionaryText) { _, newValue in
            scheduleDictionarySave(newValue)
        }
    }

    private var dictionaryCaption: String {
        let count = PersonalDictionaryStore.parse(text: dictionaryText).count
        let terms = count == 1 ? "1 term" : "\(count) terms"
        // The cap is enforced by the sanitizer (`Keyterms.sanitize`), never by
        // this string — so the number is read from the same constant. No
        // figures here: Settings → Usage is the app's only money surface.
        return "\(terms) · biases recognition toward your names and jargon. One per line. The first \(Keyterms.maxTerms) go to ElevenLabs with each dictation and each Cloud transcription of a meeting, which costs slightly more, and to your AI provider so meeting summaries spell them your way."
    }

    /// Cancel-and-restart debounce: the file is written 0.5 s after the last
    /// keystroke. `SettingsView.commitAll()` flushes whatever is pending when
    /// the window closes, so nothing is lost if the user quits mid-edit.
    private func scheduleDictionarySave(_ text: String) {
        dictionarySaveTask?.cancel()
        dictionarySaveTask = Task {
            try? await Task.sleep(for: .seconds(0.5))
            guard !Task.isCancelled else { return }
            dictation.saveDictionaryTerms(PersonalDictionaryStore.parse(text: text))
        }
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
