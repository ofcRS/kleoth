import Foundation
import KleothCore
import KleothOnDevice

/// The app's merged configuration: `Settings.load()` / `Credentials.resolve()`
/// (environment, `.env`, `~/.config/kleoth/config.json`) with the Keychain's
/// user-edited values overlaid on top. Keychain wins.
///
/// Extracted from `RecordingController` so `DictationController` reads the
/// exact same overlay without depending on the recording controller. Both
/// controllers call these on `init` and on every configuration refresh.
///
/// Until the settings item is read (`Keychain.isAvailable`: loading, or a
/// prompt that was denied) there is no overlay: `settings()` is config.json's
/// with every automatic feature off and the meetings folder last seen
/// (`Settings.withholdingStoredOptIns`), because the item may say off and it
/// wins (design `docs/plans/2026-12-09-settings-unavailable.md`).
@MainActor
enum AppConfig {
    /// `Settings.load()` + Keychain overlay (+ retired-model migration); the
    /// withheld settings while the item can't be read.
    static func settings() -> KleothCore.Settings {
        let base = fileSettings()
        guard Keychain.isAvailable else {
            return base.withholdingStoredOptIns(outputDir: lastSeenOutputDir)
        }
        let merged = mergeSettingsFromKeychain(base)
        return DemoMode.isOn ? demoLimits(merged) : merged
    }

    /// config.json's settings; the defaults on a demo launch, which never opens the file.
    static func fileSettings() -> KleothCore.Settings {
        DemoMode.isOn ? KleothCore.Settings(outputDir: DemoMode.outputDir, defaultModel: ModelCatalog.defaultModel) : KleothCore.Settings.load()
    }

    /// `Credentials.resolve()` + Keychain overlay (none while the item can't be read).
    static func credentials() -> Credentials {
        // A demo launch holds no keys, so nothing it runs can spend or upload,
        // and never opens a file that holds some.
        if DemoMode.isOn { return Credentials() }
        return mergeCredentialsFromKeychain(Credentials.resolve())
    }

    /// UserDefaults: the meetings folder the settings named the last time
    /// they were read (written by every read that gets through, and by
    /// Settings' folder pick). Not a secret, and not a setting of its own:
    /// while the item can't be read, a meeting recorded meanwhile goes where
    /// the user looks for it, not into config.json's or the default folder.
    static let lastSeenOutputDirKey = "dev.kleoth.settings.lastOutputDir"

    /// The folder to record into while the item can't be read: the one last
    /// seen, else — the first launch that keeps the key, 0.8.0's last — the
    /// one folder earlier launches left their marks on
    /// (`SettingsFolderFallback`), else nil (config.json's or `~/Kleoth`; the
    /// meeting is moved home once the settings are read).
    static var lastSeenOutputDir: URL? {
        guard !DemoMode.isOn else { return nil }
        if let path = UserDefaults.standard.string(forKey: lastSeenOutputDirKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return fallbackOutputDir
    }

    /// Worked out once per launch (UserDefaults + the search caches' markers).
    private static let fallbackOutputDir: URL? = {
        let defaults = UserDefaults.standard
        let caches = MeetingSearchIndex.defaultCacheDirectory(for: URL(fileURLWithPath: "/"))
            .deletingLastPathComponent()
        let folder = SettingsFolderFallback.folder(
            audioRepairFolders: SettingsFolderFallback.audioRepairFolders(
                from: defaults.data(forKey: RecordingController.audioRepairStateKey)),
            handOffEntries: defaults.stringArray(forKey: RecordingController.unfinishedHandOffKey) ?? [],
            searchCacheRoots: SettingsFolderFallback.searchCacheRoots(in: caches),
            isDirectory: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
        )
        return folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }()

    /// Remembers the folder of settings that were read (never on a demo launch).
    static func rememberOutputDir(_ url: URL) {
        guard !DemoMode.isOn, Keychain.isAvailable else { return }
        UserDefaults.standard.set(url.standardizedFileURL.path, forKey: lastSeenOutputDirKey)
    }

    /// Whether `folder` sits directly in the meetings folder the settings
    /// name (only meaningful once they are read).
    static func isInMeetingsFolder(_ folder: URL) -> Bool {
        folder.standardizedFileURL.deletingLastPathComponent().path == settings().outputDir.standardizedFileURL.path
    }

    private static func mergeCredentialsFromKeychain(_ base: Credentials) -> Credentials {
        var merged = base
        if let key = Keychain.get(Keychain.Account.elevenLabsKey), !key.isEmpty {
            merged.elevenLabsKey = key
        }
        if let key = Keychain.get(Keychain.Account.openRouterKey), !key.isEmpty {
            merged.openRouterKey = key
        }
        return merged
    }

    /// Overlays the Keychain values and applies `ModelCatalog.migrating` to
    /// both model slugs. The migration here is IN-MEMORY only — the Keychain
    /// keeps a retired slug until Settings opens and persists the rewrite
    /// (`SettingsView.loadFromController`), so the app works correctly from the
    /// first launch after an update without touching the Keychain on load.
    private static func mergeSettingsFromKeychain(_ base: KleothCore.Settings) -> KleothCore.Settings {
        var merged = base
        if let model = Keychain.get(Keychain.Account.defaultModel), !model.isEmpty {
            merged.defaultModel = model
        }
        if let lang = Keychain.get(Keychain.Account.transcriptionLanguage), !lang.isEmpty {
            merged.transcriptionLanguage = lang
        }
        if let auto = Keychain.get(Keychain.Account.autoTranscribe), !auto.isEmpty {
            merged.autoTranscribe = (auto == "true")
        }
        if let path = Keychain.get(Keychain.Account.outputDir), !path.isEmpty {
            merged.outputDir = URL(fileURLWithPath: path, isDirectory: true)
        }
        // Dictation keys: strict "true" opt-in, non-empty model slug.
        if let enabled = Keychain.get(Keychain.Account.dictationEnabled), !enabled.isEmpty {
            merged.dictationEnabled = (enabled == "true")
        }
        if let model = Keychain.get(Keychain.Account.dictationModel), !model.isEmpty {
            merged.dictationModel = model
        }
        if let always = Keychain.get(Keychain.Account.dictationPolishAlways), !always.isEmpty {
            merged.dictationPolishAlways = (always == "true")
        }
        // The field context is the reverse: on by default, so only "false"
        // turns it off (`Settings.dictationContext`).
        if let context = Keychain.get(Keychain.Account.dictationContext), !context.isEmpty {
            merged.dictationContext = (context != "false")
        }
        // The microphone pick: a device UID; an EMPTY stored value is the
        // user's explicit "Automatic" and overrides any `config.json` pick.
        if let device = Keychain.get(Keychain.Account.inputDevice) {
            merged.inputDeviceId = device.isEmpty ? nil : device
        }
        // One-time migration for installs that predate the provider pick — the
        // `retiredPolishModels` idiom, except this one DOES persist (a user who
        // already paid for and configured OpenRouter must never be moved off it
        // silently). With no `ai_provider` key the pick reads as Automatic,
        // whose order puts a local server / Claude Code / Codex ahead of
        // OpenRouter, so an existing user would upgrade straight into a
        // different (and much slower) backend for summaries AND dictation.
        // Seeded only when there is a working OpenRouter key AND the install has
        // been used before — `onboarding_completed` for anything since 2026-06,
        // `consent_acknowledged` for the installs that predate that flag. A
        // fresh install stays Automatic. This fires at most once: choosing
        // Automatic writes the `"auto"` sentinel, not an empty string (an empty
        // write DELETES the key, which would look like "never set" and re-seed
        // here on every settings read) — see `updateAIProvider`.
        // Only from settings that were read: a nil from an unreadable item is not "never set".
        if Keychain.isAvailable,
           Keychain.get(Keychain.Account.aiProvider) == nil,
           let openRouterKey = Keychain.get(Keychain.Account.openRouterKey), !openRouterKey.isEmpty,
           Keychain.get(Keychain.Account.onboardingCompleted) == "true"
            || Keychain.get(Keychain.Account.consentAcknowledged) == "true" {
            Keychain.set(AIProvider.openRouter.rawValue, Keychain.Account.aiProvider)
            merged.providerSettings.pick = .openRouter
        }
        // AI provider: a stored `"auto"` is the user's explicit Automatic and
        // overrides any `config.json` pick (the `input_device` idiom;
        // `AIProvider.parse` maps `"auto"`/unknown → nil).
        if let pick = Keychain.get(Keychain.Account.aiProvider) {
            merged.providerSettings.pick = AIProvider.parse(pick)
        }
        if let url = Keychain.get(Keychain.Account.localServerURL), let normalized = ProviderSettings.normalizeServerURL(url) {
            merged.providerSettings.localServerURL = normalized
        }
        if let key = Keychain.get(Keychain.Account.localServerKey) {
            merged.providerSettings.localServerKey = key.isEmpty ? nil : key
        }
        if let models = Keychain.get(Keychain.Account.aiModels), !models.isEmpty {
            merged.providerSettings.models = ProviderSettings.parseModels(models)
        }
        // Meeting covers: a stored "off" is the user's explicit Off and overrides a config.json engine.
        // Trimmed and lowercased like `CoverSettings.load`, so both sources read a value the same way.
        if let engine = Keychain.get(Keychain.Account.coverEngine), !engine.isEmpty {
            let raw = engine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            merged.coverSettings.engine = CoverEngine(rawValue: raw)      // "off" / unknown → nil
        }
        if let automatic = Keychain.get(Keychain.Account.coverAutomatic), !automatic.isEmpty {
            merged.coverSettings.automatic = (automatic != "false")
        }
        if let style = Keychain.get(Keychain.Account.coverStyle), !style.isEmpty {
            let raw = style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            merged.coverSettings.style = CoverStyle(rawValue: raw)          // "random", an old style, unknown → nil
        }
        if let models = Keychain.get(Keychain.Account.coverModels), !models.isEmpty {
            merged.coverSettings.models = CoverSettings.parseModels(models)
        }
        // Call detection: strict "true" opt-in; the ignore list is a JSON object string.
        if let detection = Keychain.get(Keychain.Account.meetingDetection), !detection.isEmpty {
            merged.meetingDetection = (detection == "true")
        }
        if let ignored = Keychain.get(Keychain.Account.meetingDetectionIgnored), !ignored.isEmpty {
            merged.meetingDetectionIgnored = MeetingDetectionIgnored.parse(ignored)
        }
        // "Check that": the same strict "true" opt-in; every key is stored under
        // its own `live_check_*` name, and a stored one wins over config.json.
        // A cleared field is deleted (`Keychain.set("")`), so config.json's
        // value comes back, as for the keys above.
        var liveCheck: [String: String] = [:]
        for key in LiveCheckSettings.Key.all {
            if let value = Keychain.get(key) { liveCheck[key] = value }
        }
        if !liveCheck.isEmpty { merged.liveCheck = merged.liveCheck.overlaid(with: liveCheck) }
        // After a meeting: every key under its own `after_meeting_*` name (the webhook
        // secret included: a credential, kept in this Keychain item). A key the app set
        // wins, "false" and a cleared field included (stored as
        // `AfterMeetingSettings.clearedValue`, as the item drops an empty string); a key it
        // never set shows config.json's value (review item 9).
        var afterMeeting: [String: String] = [:]
        for key in AfterMeetingSettings.Key.all {
            if let value = Keychain.get(key) { afterMeeting[key] = value }
        }
        if !afterMeeting.isEmpty { merged.afterMeeting = merged.afterMeeting.overlaid(with: afterMeeting) }
        // Personal context in summaries: the same strict "true" opt-in.
        if let personal = Keychain.get(Keychain.Account.personalContext), !personal.isEmpty {
            merged.personalContext = (personal == "true")
        }
        merged.defaultModel = ModelCatalog.migrating(merged.defaultModel)
        // Chains `ModelCatalog.migrating` and the retired polish defaults
        // (`DictationDefaults.retiredPolishModels`).
        merged.dictationModel = DictationDefaults.migratingPolishModel(merged.dictationModel)
        return merged
    }

    /// Demo mode: every folder is the demo folder and nothing starts on its
    /// own. Covers stay Off, so no cover is ever drawn;
    /// `CoverController.showsCovers` still shows the pictures the folder holds.
    private static func demoLimits(_ settings: KleothCore.Settings) -> KleothCore.Settings {
        var limited = settings
        limited.outputDir = DemoMode.outputDir
        limited.dictationEnabled = false
        limited.autoTranscribe = false
        limited.coverSettings = CoverSettings()
        limited.meetingDetection = false      // no controller runs on a demo launch anyway
        limited.liveCheck = LiveCheckSettings()   // nothing leaves a demo launch
        limited.personalContext = false           // no summary runs on a demo launch either
        limited.afterMeeting = AfterMeetingSettings()   // no action runs or asks for access
        return limited
    }

    /// What a normal launch would make of the values stored now, for the
    /// `settings` script's check of them. Nothing that runs gets these.
    static var demoStored: (settings: KleothCore.Settings, credentials: Credentials)? {
        guard DemoMode.isOn else { return nil }
        return (mergeSettingsFromKeychain(fileSettings()), mergeCredentialsFromKeychain(Credentials()))
    }

    // MARK: - Personal context

    /// The personal-context block for a summary of the meeting in `meetingDir`
    /// (design 2026-12-06), or nil: the switch off (then nothing is read at
    /// all), a demo launch, or nothing to send. Runs off the main actor: it
    /// scans the meetings' `meta.json` and rewrites this meeting's people files.
    static func personalContextBlock(meetingDir: URL, metadata: MeetingMetadata) async -> PersonalContextBlock? {
        let settings = settings()
        guard settings.personalContext, !DemoMode.isOn else { return nil }
        let outputDir = settings.outputDir
        return await Task.detached(priority: .userInitiated) {
            PersonalContext(outputDir: outputDir).prepare(meetingDir: meetingDir, metadata: metadata)
        }.value
    }

    // MARK: - Personal dictionary

    /// The one personal dictionary: dictation's keyterms and polish spellings,
    /// a meeting's cloud keyterms and summary spellings. A demo launch (the
    /// smoke test opens Settings → Dictation) reads and writes its own folder's
    /// copy, never `~/.config/kleoth/dictionary.json`.
    static var dictionaryStore: PersonalDictionaryStore {
        DemoMode.isOn
            ? PersonalDictionaryStore(url: DemoMode.outputDir.appendingPathComponent("dictionary.json"))
            : PersonalDictionaryStore()
    }

    // MARK: - AI providers

    /// One detector for the whole app. Its 10 min cache is what keeps a
    /// dictation off the CLI/server probes on the hot path; every provider
    /// setting change calls `refresh()`, so a stale cache is never what the
    /// user is looking at after they edit something.
    static let detector = ProviderDetector(probes: .standard(
        locator: .standard,
        runner: FoundationProcessRunner(),
        transport: URLSessionTransport(),
        apple: { AppleOnDeviceClient.availability() }), cacheTTL: 600)

    /// The factory for one resolution pass: every backend the user could be
    /// routed to, wired with the app's transport, runner and Apple adapter.
    static func factory(settings: KleothCore.Settings, credentials: Credentials) -> ProviderFactory {
        ProviderFactory(
            settings: settings.effectiveProviderSettings,
            openRouterKey: credentials.openRouterKey,
            transport: URLSessionTransport(),
            runner: FoundationProcessRunner(),
            locator: .standard,
            appleClient: AppleOnDeviceClient.availability().isAvailable ? AppleOnDeviceClient() : nil)
    }

    /// The summarizer for the current settings, or the `ProviderError` that
    /// says why there is none.
    static func makeSummarizer() async throws -> (Summarizer, ProviderFactory.Selection) {
        // A demo launch reaches no provider — not a CLI, not a local server —
        // even from a click on its window.
        if DemoMode.isOn { throw CancellationError() }
        let settings = settings()
        let credentials = credentials()
        let factory = factory(settings: settings, credentials: credentials)
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials.openRouterKey)
        let selection = try factory.select(task: .summary, snapshot: snapshot).get()
        var summarizer = try factory.summarizer(for: selection)
        // Read per summary, so a term added in Settings applies to the next one.
        summarizer.preferredSpellings = dictionaryStore.sentTerms()
        return (summarizer, selection)
    }

    /// The summary provider for an after-meeting "Your prompt" (design
    /// 2026-12-08 §4), resolved like a summary, when the action runs.
    static func makePromptBackend() async throws -> AfterMeetingPromptBackend {
        if DemoMode.isOn { throw CancellationError() }
        let settings = settings()
        let credentials = credentials()
        let factory = factory(settings: settings, credentials: credentials)
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials.openRouterKey)
        let selection = try factory.select(task: .summary, snapshot: snapshot).get()
        return AfterMeetingPromptBackend(client: try factory.client(for: selection.provider), model: selection.model,
                                         provider: selection.provider)
    }

    /// The dictation polisher for the current settings, or the `ProviderError`
    /// that says why there is none.
    static func makePolisher() async throws -> (DictationPolisher, ProviderFactory.Selection) {
        if DemoMode.isOn { throw CancellationError() }
        let settings = settings()
        let credentials = credentials()
        let factory = factory(settings: settings, credentials: credentials)
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials.openRouterKey)
        let selection = try factory.select(task: .dictation, snapshot: snapshot).get()
        return (try factory.polisher(for: selection), selection)
    }

    /// What both tasks resolve to right now — the Settings footer, the popover
    /// and onboarding read this.
    static func providerStatus() async -> ProviderStatus {
        let settings = settings()
        let credentials = credentials()
        let factory = factory(settings: settings, credentials: credentials)
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials.openRouterKey)
        return ProviderStatus(
            snapshot: snapshot,
            summary: factory.select(task: .summary, snapshot: snapshot),
            dictation: factory.select(task: .dictation, snapshot: snapshot))
    }

    // MARK: - Meeting covers

    /// The scene writer for a cover, or the `ProviderError` that says why
    /// there is none. It is the `.summary` resolution through the same
    /// detector: the scene is written by the backend that already summarized
    /// the whole transcript, so a cloud image engine only ever sees the scene.
    static func makeSceneWriter() async throws -> (CoverSceneWriter, ProviderFactory.Selection) {
        // A demo launch reaches no provider, as in `makeSummarizer`.
        if DemoMode.isOn { throw CancellationError() }
        let settings = settings()
        let credentials = credentials()
        var factory = factory(settings: settings, credentials: credentials)
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials.openRouterKey)
        let selection = try factory.select(task: .summary, snapshot: snapshot).get()
        // The scene call gets the fail-fast transport so offline reads "No internet connection" (spec §5); summaries keep the waiting one.
        factory.transport = CoverEngineFactory.cloudTransport
        return (CoverSceneWriter(client: try factory.client(for: selection.provider), model: selection.model), selection)
    }

    /// The image engines for the current settings. Built per use, not cached,
    /// so a key or server URL edited in Settings applies to the next cover.
    static func coverEngineFactory() -> CoverEngineFactory {
        CoverEngineFactory(
            settings: settings(),
            credentials: credentials(),
            runner: FoundationProcessRunner(),
            locator: .standard,
            cloudTransport: CoverEngineFactory.cloudTransport,
            localTransport: CoverEngineFactory.localTransport)
    }

    /// What `coverStatus` looks at in a demo picture; nil: nothing is known.
    @MainActor static var demoCoverFacts: (snapshot: ProviderSnapshot, settings: Settings)?

    /// Each engine's state for Settings → Summaries → Covers (§3.1).
    /// Read from the shared detector's snapshot, so it runs no probes of its
    /// own while the cache is warm. OpenRouter and Codex show their provider
    /// rows as they are; the local server's row names the image model instead
    /// of the server's model count.
    static func coverStatus() async -> [CoverEngine: ProviderAvailability] {
        // A demo launch probes nothing.
        if DemoMode.isOn { return await demoCoverFacts.map { coverStatus($0.snapshot, settings: $0.settings) } ?? [:] }
        let settings = settings()
        let snapshot = await detector.snapshot(settings: settings.effectiveProviderSettings, openRouterKey: credentials().openRouterKey)
        return coverStatus(snapshot, settings: settings)
    }

    private static func coverStatus(_ snapshot: ProviderSnapshot, settings: Settings) -> [CoverEngine: ProviderAvailability] {
        var status: [CoverEngine: ProviderAvailability] = [:]
        status[.openRouter] = snapshot[.openRouter] ?? .unavailable(reason: "No API key")    // "API key set" / "No API key"
        status[.codex] = snapshot[.codex] ?? .unavailable(reason: "Not installed")           // "Codex 0.153.4 · signed in" / "Not installed" / "Not signed in"
        // "localhost:11434", spelled by the same helper as the provider rows so the two never drift.
        let host = ProviderDetector.hostLabel(settings.providerSettings.localServerURL)
        let model = settings.coverSettings.model(for: .localServer)
        switch snapshot[.localServer] {
        case let .available(_, models)?:
            // Unverified that Ollama lists image models in /v1/models (spec §4.4): a server
            // that is up but does not list the model says so, and the first draw reports a
            // missing model for real. Ollama lists ids with their tag, so a pulled
            // `x/flux2-klein` appears as `x/flux2-klein:latest`.
            let listed = models.contains(model) || models.contains(model + ":latest")
            status[.localServer] = .available(detail: listed
                ? "Ollama at \(host) · \(model) ready"
                : "Ollama at \(host) · run ollama pull \(model)")
        case let .unavailable(reason)?:
            status[.localServer] = .unavailable(reason: reason)                                // "No server at http://localhost:11434"
        case nil:
            status[.localServer] = .unavailable(reason: "Not detected")
        }
        return status
    }
}
