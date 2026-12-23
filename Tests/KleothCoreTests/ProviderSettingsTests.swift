import Testing
import Foundation
@testable import KleothCore

@Suite struct ProviderSettingsTests {
    @Test func defaultsWhenNothingIsConfigured() {
        let settings = ProviderSettings.load(config: [:])
        #expect(settings.pick == nil)
        #expect(settings.localServerURL == ProviderSettings.defaultLocalServerURL)
        #expect(settings.localServerKey == nil)
        #expect(settings.models.isEmpty)
        #expect(settings.model(for: .summary, on: .claudeCode) == "sonnet")
    }

    @Test func parsesEveryKey() {
        let settings = ProviderSettings.load(config: [
            "ai_provider": "codex",
            "local_server_url": "http://localhost:1234/v1",
            "local_server_key": "test-key",
            "ai_models": #"{"claude-code":{"summary":"opus"},"local":{"dictation":"qwen3"}}"#,
        ])
        #expect(settings.pick == .codex)
        #expect(settings.localServerURL.absoluteString == "http://localhost:1234/v1")
        #expect(settings.localServerKey == "test-key")
        #expect(settings.model(for: .summary, on: .claudeCode) == "opus")
        #expect(settings.model(for: .dictation, on: .claudeCode) == "haiku")
        #expect(settings.model(for: .dictation, on: .localServer) == "qwen3")
    }

    @Test func badValuesFallBack() {
        let settings = ProviderSettings.load(config: [
            "ai_provider": "nope",
            "local_server_url": "not a url at all",
            "ai_models": "{{{",
        ])
        #expect(settings.pick == nil)
        #expect(settings.localServerURL == ProviderSettings.defaultLocalServerURL)
        #expect(settings.models.isEmpty)
    }

    @Test func urlWithoutSchemeGetsHTTPAndTrailingSlashIsDropped() {
        let settings = ProviderSettings.load(config: ["local_server_url": "localhost:11434/v1/"])
        #expect(settings.localServerURL.absoluteString == "http://localhost:11434/v1")
    }

    @Test func settingModelRoundTripsThroughJSON() throws {
        var settings = ProviderSettings.load(config: [:])
        settings = settings.settingModel("opus", for: .summary, on: .claudeCode)
        settings = settings.settingModel("llama3", for: .dictation, on: .localServer)
        let reloaded = ProviderSettings.load(config: ["ai_models": settings.modelsJSON])
        #expect(reloaded.models == settings.models)
        #expect(reloaded.model(for: .summary, on: .claudeCode) == "opus")
        // Unknown providers/tasks in a stored blob are ignored, not fatal.
        let lenient = ProviderSettings.parseModels(#"{"gemini":{"summary":"x"},"codex":{"poem":"y","summary":"o3"}}"#)
        #expect(lenient == [.codex: [.summary: "o3"]])
    }

    @Test func settingsLoadCarriesProviderSettings() {
        let settings = Settings.load(config: ["ai_provider": "local"])
        #expect(settings.providerSettings.pick == .localServer)
    }

    /// `default_model` / `dictation_model` keep meaning "OpenRouter's models"
    /// (spec §4): the provider layer must read them rather than fall back to
    /// `AIProvider.defaultModel(for:)`. Note `Settings.load(config:)` parses
    /// `dictation_model` but NOT `default_model` — in the app the latter arrives
    /// through the Keychain overlay, which assigns `settings.defaultModel`, so
    /// that is how it is driven here.
    @Test func effectiveProviderSettingsSeedsOpenRouterFromLegacyKeys() {
        var settings = Settings.load(config: ["dictation_model": "a/b"])
        settings.defaultModel = "x/y"
        #expect(settings.effectiveProviderSettings.model(for: .summary, on: .openRouter) == "x/y")
        #expect(settings.effectiveProviderSettings.model(for: .dictation, on: .openRouter) == "a/b")

        // An explicit `ai_models` override wins over the legacy key.
        var overridden = Settings.load(config: ["ai_models": #"{"openrouter":{"summary":"o/p"}}"#])
        overridden.defaultModel = "x/y"
        #expect(overridden.effectiveProviderSettings.model(for: .summary, on: .openRouter) == "o/p")
        // The task without an override still falls back to the legacy key.
        #expect(overridden.effectiveProviderSettings.model(for: .dictation, on: .openRouter)
                == DictationDefaults.polishModel)
        // Seeding never mutates the stored settings.
        #expect(overridden.providerSettings.models[.openRouter]?[.dictation] == nil)
    }

    /// An address typed in Settings: one that can't be used must not become the default.
    @Test func aTypedServerAddress() {
        #expect(ProviderSettings.typedServerURL("  ") == ProviderSettings.defaultLocalServerURL)
        #expect(ProviderSettings.typedServerURL("gpu-box:11434/v1/")?.absoluteString == "http://gpu-box:11434/v1")
        for wrong in ["http://", "gpu box:11434", "https:///v1"] {
            #expect(ProviderSettings.typedServerURL(wrong) == nil, "\(wrong)")
        }
    }
}
