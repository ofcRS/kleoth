import SwiftUI
import KleothCore

/// Settings → Meetings, after Summarization: meeting covers (design docs
/// `2026-09-24-meeting-illustrations.md` §3.1 and
/// `2026-12-16-covers-looks-and-rating.md` §2, §5). The engine picker is the
/// opt-in — Off by default, because every engine spends money, plan quota or
/// GPU memory — with a live status line per engine; once an engine is picked,
/// the automatic toggle, the look and (for the HTTP engines) the image model.
/// Plain rows and one caption per engine: no artwork in Settings, and no
/// prices, since money stays in Accounts → Usage.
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
            Picker("Covers", selection: $coverEngine) {
                Text("Off").tag(CoverEngine.offValue)
                ForEach(CoverEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine.rawValue)
                }
            }
            .onChange(of: coverEngine) { oldValue, newValue in
                // A model typed for the old engine but never submitted would be
                // lost to the re-seed below, so it is written first, compared
                // trimmed as `commitAll()` does. Only on a pick (the new value
                // differs from the stored engine): on a `loadFromController()`
                // re-seed the field already holds the NEW engine's override,
                // which must never land on the old one.
                if newValue != stored.engineStorageValue,
                   let old = CoverEngine(rawValue: oldValue), old.takesModel,
                   coverModel.trimmingCharacters(in: .whitespacesAndNewlines) != (stored.models[old] ?? "") {
                    controller.updateCoverModel(coverModel, for: old)
                }
                // The model field edits the picked engine's override: show what
                // is stored for the new one (the `syncProviderModels` idiom).
                coverModel = CoverEngine(rawValue: newValue).flatMap { stored.models[$0] } ?? ""
                guard newValue != stored.engineStorageValue else { return }
                controller.updateCoverEngine(CoverEngine(rawValue: newValue))
            }
            // Keep the status lines honest while the window is open. Cheap: the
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

            ForEach(CoverEngine.allCases) { engine in
                LabeledContent(engine.displayName) {
                    Text(statusText(engine))
                        .foregroundStyle(isAvailable(engine) ? KleothPalette.successTint : .secondary)
                        .multilineTextAlignment(.trailing)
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

                Picker("Look", selection: $coverStyle) {
                    Text("Random for each meeting").tag(CoverSettings.randomStyleValue)
                    Divider()
                    ForEach(CoverStyle.allCases) { style in
                        Text(style.displayName).tag(style.rawValue)
                    }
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
            Text("Covers")
        } footer: {
            captionFooter(caption)
        }
    }

    // MARK: - Status

    private func isAvailable(_ engine: CoverEngine) -> Bool {
        status[engine]?.isAvailable ?? false
    }

    /// The engine's status line; "…" until the first status lands, as the AI
    /// provider rows read while the detector is still checking.
    private func statusText(_ engine: CoverEngine) -> String {
        switch status[engine] {
        case let .available(detail, _): return detail
        case let .unavailable(reason): return reason
        case nil: return "…"
        }
    }

    // MARK: - Caption

    /// Who reads what, and what the picked engine sees and spends, in words
    /// (covers looks and rating design §5). A cloud engine's caption opens
    /// with the names it now gets: the owner's call (design §11) was to tell
    /// existing users, not to ask them again. Never a price: money appears
    /// only in Accounts → Usage.
    private var caption: String {
        let what = "Your summary provider writes a scene from the meeting's title, summary and action items, the covers of the meetings around it, and your comments on covers."
        let random = "Random skips the last two looks and favours the ones you rate well."
        func names(_ engine: String) -> String {
            "Product, project, customer and brand names from your meetings go to \(engine). Kleoth checks each scene for the names of the meeting's participants and takes out any it finds."
        }
        let only = "gets only that scene, and some looks write one of those names into the picture."
        switch pickedEngine {
        case nil:
            return "Draws one picture per meeting that shows what it was about, across the top of the meeting page. Pick an engine to turn it on."
        case .localServer?:
            return "\(what) Your local server draws it on this Mac. \(random)"
        case .codex?:
            return "\(names("OpenAI through Codex")) \(what) Codex \(only) About a minute per cover; it uses your ChatGPT plan's limits. \(random)"
        case .openRouter?:
            return "\(names("OpenRouter")) \(what) OpenRouter \(only) Each cover is billed to your OpenRouter account (Accounts → Usage). \(random)"
        }
    }

    /// The standard quiet footer caption used under each Settings section.
    /// Duplicated from `SettingsView` on purpose, as the other section files
    /// do: that one is `private` to its own type.
    private func captionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, KleothMetrics.spacingXS)
    }
}
