import SwiftUI
import KleothCore

/// Settings → Summaries: meeting covers (design docs
/// `2026-09-24-meeting-illustrations.md` §3.1 and
/// `2026-12-16-covers-looks-and-rating.md` §2, §5). The engine picker is the
/// opt-in — Off by default, because every engine spends money, plan quota or
/// GPU memory. An engine that can't draw says so in the picker; the picked one's
/// state is under it, with what to do. Once an engine is picked, the automatic toggle, the look and (for the HTTP engines) the image model.
/// Plain rows and short captions: no artwork in Settings, and no
/// prices, since money stays in AI and Keys, Usage.
///
/// The four values live in `SettingsView` so `commitAll()` can flush an
/// unsubmitted model edit when the window goes away. `loadFromController()`
/// seeds them from the stored settings while this section may already be
/// mounted, and `.onChange` cannot tell that re-seed from a pick, so every
/// handler writes only a value that differs from the stored one: opening
/// Settings writes nothing.
struct SettingsCoversSection: View {
    @EnvironmentObject private var controller: RecordingController
    /// "off" or a `CoverEngine` raw value.
    @Binding var coverEngine: String
    @Binding var coverAutomatic: Bool
    /// "random" or a `CoverStyle` raw value.
    @Binding var coverStyle: String
    /// The picked engine's stored override ("" = its default, shown as the
    /// placeholder). Local server and OpenRouter only.
    @Binding var coverModel: String

    /// The last `AppConfig.coverStatus()`; empty until the first one lands.
    @State private var status: [CoverEngine: ProviderAvailability] = [:]

    private var stored: CoverSettings { controller.settings.coverSettings }

    private var pickedEngine: CoverEngine? { CoverEngine(rawValue: coverEngine) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                enginePicker
                if let engine = pickedEngine { state(of: engine) }
            }
            // `SettingsView` fills the model field for the new engine, after it
            // wrote what was typed for the old one.
            .onChange(of: coverEngine) { _, newValue in
                guard newValue != stored.engineStorageValue else { return }
                controller.updateCoverEngine(CoverEngine(rawValue: newValue))
            }
            // Keep the states honest while the window is open. Cheap: the
            // shared detector caches for 10 min, so this only picks up changes.
            // It rides on the always-present picker row, not the Section — a
            // `Form` should see an unmodified `Section` (the provider section's
            // idiom).
            .task {
                while !Task.isCancelled {
                    status = await AppConfig.coverStatus()
                    try? await Task.sleep(for: .seconds(5))
                }
            }

            if let engine = pickedEngine {
                // Picking an engine never resets this: `cover_automatic` is on
                // unless stored as "false", so it reads as on the first time.
                Toggle("Draw automatically after the summary", isOn: $coverAutomatic)
                    .onChange(of: coverAutomatic) { _, newValue in
                        guard newValue != stored.automatic else { return }
                        controller.updateCoverAutomatic(newValue)
                    }

                Picker(selection: $coverStyle) {
                    Text("Random for each meeting").tag(CoverSettings.randomStyleValue)
                    Divider()
                    ForEach(CoverStyle.allCases) { style in
                        Text(style.displayName).tag(style.rawValue)
                    }
                } label: {
                    SettingsRowLabel("Look", coverStyle == CoverSettings.randomStyleValue ? SettingsText.randomLook : nil)
                }
                .onChange(of: coverStyle) { _, newValue in
                    guard newValue != stored.styleStorageValue else { return }
                    controller.updateCoverStyle(CoverStyle(rawValue: newValue))
                }

                if engine.takesModel {
                    // Return commits; a keystroke does not (each write is a
                    // Keychain write). `SettingsView.commitAll()` flushes an
                    // unsubmitted edit when the window closes.
                    TextField("Image model", text: $coverModel, prompt: Text(engine.defaultModel))
                        .onSubmit { controller.updateCoverModel(coverModel, for: engine) }
                }
            }
        } header: {
            SettingsSectionTitle("Covers")
        }
    }

    // MARK: - Engine

    /// The closed picker shows only the name where macOS allows it (15): the
    /// reason stands right under it.
    @ViewBuilder
    private var enginePicker: some View {
        if #available(macOS 15, *) {
            Picker(selection: $coverEngine) {
                engineChoices
            } label: {
                SettingsRowLabel("Drawn by", line)
            } currentValueLabel: {
                Text(pickedEngine?.displayName ?? "Off")
            }
        } else {
            Picker(selection: $coverEngine) {
                engineChoices
            } label: {
                SettingsRowLabel("Drawn by", line)
            }
        }
    }

    @ViewBuilder
    private var engineChoices: some View {
        Text("Off").tag(CoverEngine.offValue)
        ForEach(CoverEngine.allCases) { engine in
            Text(SettingsText.coverEngineChoice(engine, status[engine])).tag(engine.rawValue)
        }
    }

    private func state(of engine: CoverEngine) -> some View {
        let text = SettingsText.coverEngineState(engine, status[engine])
        return HStack(spacing: KleothMetrics.spacingS) {
            switch status[engine] {
            case nil:
                Text(text)
                    .foregroundStyle(.secondary)
            case .available?:
                // No check mark: a server that is up may still lack the model,
                // and then this line says what to run.
                Text(text)
            case .unavailable?:
                KleothStatusLabel(text, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                Spacer(minLength: KleothMetrics.spacingS)
                switch engine {
                case .openRouter:
                    Button("Add Key…") { SettingsRouting.shared.go(to: .aiAndKeys, anchor: .keys) }
                case .localServer:
                    Button("Change…") { SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider) }
                        .accessibilityLabel("Change the server's address")
                case .codex:
                    EmptyView()
                }
            }
        }
        .font(KleothFont.small)
    }

    // MARK: - Line

    /// Who reads what (covers looks and rating design §5) and what the picked
    /// engine spends. Never a price: money appears only in AI and Keys, Usage.
    private var line: String {
        guard let engine = pickedEngine else { return SettingsText.coversOff }
        return SettingsText.covers(engine: engine, summaryAI: controller.aiInUse(.summary)) + "\n" + SettingsText.coverEngine(engine)
    }
}
