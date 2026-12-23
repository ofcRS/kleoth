import SwiftUI
import KleothCore

/// Settings → AI and Keys, top: which backend runs summaries and dictation
/// polish. One picker (Automatic + the five providers), the local server's
/// URL/key when relevant, a live status row per provider and a footer that
/// says what each task resolves to right now.
struct SettingsAIProviderSection: View {
    @EnvironmentObject private var controller: RecordingController
    @Binding var aiProvider: String
    @Binding var localServerURL: String
    @Binding var localServerKey: String
    let save: SettingsSave

    private var status: ProviderStatus? { controller.providerStatus }

    /// The pick as stored right now, in the picker's own vocabulary.
    private var storedProvider: String {
        controller.settings.providerSettings.pick?.rawValue ?? "auto"
    }

    var body: some View {
        Section {
            Picker("AI provider", selection: $aiProvider) {
                Text("Automatic").tag("auto")
                ForEach(AIProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider.rawValue)
                }
            }
            // Only a real change is written: `loadFromController()` seeds this
            // from the stored pick while the picker is already mounted, and a
            // no-op write would drop the detector's cache and re-spawn every
            // probe just for opening the window.
            .onChange(of: aiProvider) { _, newValue in
                guard newValue != storedProvider else { return }
                controller.updateAIProvider(newValue)
            }
            // Keep the status rows honest while the window is open. Cheap: the
            // detector caches for 10 min, so this only picks up changes. It
            // rides on the always-present picker row rather than the Section
            // itself — a `Form` should see an unmodified `Section` (the same
            // reason the Dictation page polls from its switch).
            .task {
                while !Task.isCancelled {
                    await controller.refreshProviderStatus()
                    try? await Task.sleep(for: .seconds(5))
                }
            }

            if showsServerFields {
                SettingsField("Server URL", line: ProviderSettings.typedServerURL(localServerURL) == nil ? SettingsText.serverURLUnusable : nil,
                              text: $localServerURL, prompt: ProviderSettings.defaultLocalServerURL.absoluteString) {
                    save(.localServerURL)
                }
                // Never displayed and never logged: the token only ever goes to
                // the Keychain and out as the server's `Authorization` header.
                SettingsField("Server key (optional)", text: $localServerKey, isSecret: true) { save(.localServerKey) }
            }

            ForEach(AIProvider.allCases) { provider in
                LabeledContent(provider.displayName) {
                    Text(availabilityText(provider))
                        .foregroundStyle(isAvailable(provider) ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            SettingsSectionHeader("AI") {
                SettingsRefreshButton(label: "Check again", help: "Check again which tools and servers are available") {
                    Task {
                        await AppConfig.detector.refresh()
                        await controller.refreshProviderStatus()
                    }
                }
            }
        } footer: {
            Text(status?.footerText ?? "Checking installed AI tools…")
                .font(KleothFont.small)
                .foregroundStyle(.secondary)
        }
    }

    /// The URL/key fields show when the local server is picked, is what
    /// Automatic resolved to for either task, or draws the covers.
    private var showsServerFields: Bool {
        if aiProvider == AIProvider.localServer.rawValue || controller.settings.coverSettings.engine == .localServer { return true }
        guard let status else { return false }
        for result in [status.summary, status.dictation] {
            if case let .success(selection) = result, selection.provider == .localServer { return true }
        }
        return false
    }

    private func isAvailable(_ provider: AIProvider) -> Bool {
        status?.snapshot[provider]?.isAvailable ?? false
    }

    private func availabilityText(_ provider: AIProvider) -> String {
        switch status?.snapshot[provider] {
        case let .available(detail, _): return detail
        case let .unavailable(reason): return reason
        case nil: return "…"
        }
    }
}
