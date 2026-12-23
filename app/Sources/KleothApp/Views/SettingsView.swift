import AppKit
import KleothCapture
import KleothCore
import SwiftUI

/// The Settings window: a sidebar of eight pages (`SettingsPage`), each a
/// plain grouped `Form` under its own title in the title bar. No chrome of its
/// own: a banner-per-page cut (serif title, gradient card, art) was rejected
/// on sight (2026-09-10). Keep this window undecorated.
///
/// The fields of every page live here, so that one save covers them all: a
/// page gets bindings and `save(_:)`. A field is written on Return, when it
/// loses the focus, before the page changes and when the window closes, and
/// only if it was edited (`SettingsFormValues.commit`).
struct SettingsView: View {
    @EnvironmentObject private var controller: RecordingController
    /// Dictation state and settings. `@EnvironmentObject`, never
    /// `DictationController.shared` — a plain static read doesn't subscribe the
    /// view, so the live Accessibility state would never refresh.
    @EnvironmentObject private var dictation: DictationController

    // Local editable copies; committed to the controller (and Keychain) on change.
    @State private var elevenLabsKey: String = ""
    @State private var openRouterKey: String = ""
    @State private var outputDirPath: String = ""
    @State private var userName: String = ""
    @State private var selectedModel: String = ""

    /// The AI provider pick ("auto" or an `AIProvider` raw value), the local
    /// server's API root and its optional bearer token.
    @State private var aiProvider: String = "auto"
    @State private var localServerURL: String = ""
    @State private var localServerKey: String = ""
    /// The model each task uses on an AI other than OpenRouter, with the AI it
    /// is for (OpenRouter has `selectedModel` and `dictationModel`). Filled
    /// again by `syncProviderModels()` when another AI takes over.
    @State private var summaryModel = SettingsFormValues.Model()
    @State private var cleanUpModel = SettingsFormValues.Model()

    /// The dictation polish model, and the personal dictionary as editor text.
    /// Both live here (not in their pages) so `commitAll()` can flush
    /// unsubmitted edits, and so `refreshModels` can pin the slug in the catalog.
    @State private var dictationModel: String = ""
    @State private var dictionaryText: String = ""
    /// What the editor last loaded or saved. `commitAll()` writes the
    /// dictionary only when the text changed: `PersonalDictionaryStore.load()`
    /// is fail-soft (a malformed `dictionary.json` reads as empty), so an
    /// unconditional write on close would replace the user's unreadable file
    /// with `[]` — every term gone, no Trash, no undo.
    @State private var loadedDictionaryText: String = ""

    /// The live, filtered summarization-model catalog backing the picker. Seeded
    /// synchronously from ``ModelCatalog/curatedFallback`` for first paint /
    /// offline, then refreshed from the live OpenRouter feed in `.task`. The
    /// default and the current selection are always present (the catalog filter
    /// guarantees it), so an externally-configured choice never vanishes.
    @State private var availableModels: [String] = []
    /// True while the live catalog fetch is in flight (drives a small spinner).
    @State private var isRefreshingModels = false

    /// On-device (WhisperKit) transcription model status, read from disk on
    /// appear and refreshed when a download finishes (see
    /// ``RecordingController/modelDownloadProgress``).
    @State private var modelDownloaded = false
    @State private var modelSizeBytes: Int64 = 0

    /// Preferred on-device transcription language ("auto" = detect). Pinning a
    /// language is the bulletproof fix when auto-detection would otherwise misread
    /// a quiet/short opening as English.
    @State private var transcriptionLanguage: String = "auto"

    /// Whether a finished recording is transcribed automatically (opt-in; off
    /// means recordings wait in the list as "Not transcribed").
    @State private var autoTranscribe: Bool = false

    /// The microphone pick (a device UID; "" = Automatic) and the devices
    /// CoreAudio lists, refreshed while the window is open so a headset that
    /// connects shows up without reopening Settings.
    @State private var inputDeviceId: String = ""
    @State private var inputDevices: [InputDevice] = []

    /// Account usage, the only place money appears in the app.
    @State private var usage = SettingsUsage()

    /// Meeting covers (`SettingsCoversSection`): the engine ("off" or a
    /// `CoverEngine` raw value), the automatic toggle, the look ("random" or a
    /// `CoverStyle` raw value) and the image model with its engine.
    @State private var coverEngine: String = CoverEngine.offValue
    @State private var coverAutomatic: Bool = true
    @State private var coverStyle: String = CoverSettings.randomStyleValue
    @State private var coverModel = SettingsFormValues.Model()

    /// Provider prefixes that OpenRouter 404s for an account with its no-train
    /// setting on (see CLAUDE.md). A fixed list: the account's settings are never read. A stored default with one of these prefixes (e.g. the obsolete
    /// `openai/gpt-4.1-mini`) is migrated to ``ModelCatalog/defaultModel`` on load.
    private static let blockedProviderPrefixes = ["openai/", "mistralai/", "qwen/", "x-ai/"]

    /// On-device transcription language choices: automatic detection plus a
    /// curated set of common languages to pin. Values are Whisper language codes
    /// ("auto" = detect). Non-private so the onboarding language picker reuses the
    /// exact same list rather than duplicating it.
    static let transcriptionLanguages: [(code: String, label: String)] = [
        ("auto", "Auto-detect"),
        ("en", "English"),
        ("uk", "Ukrainian"),
        ("de", "German"),
        ("fr", "French"),
        ("es", "Spanish"),
        ("it", "Italian"),
        ("pt", "Portuguese"),
        ("pl", "Polish"),
        ("nl", "Dutch"),
        ("tr", "Turkish"),
        ("zh", "Chinese"),
        ("ja", "Japanese"),
        ("ko", "Korean"),
        ("ru", "Russian"),
    ]

    /// The page the window opens on, remembered across openings. A value from
    /// before the eight pages leads to the page its settings moved to.
    @AppStorage(SettingsPage.storageKey) private var pageId: String = SettingsPage.overview.rawValue
    /// "Go there" requests: the Overview, a meeting without an AI, the pill.
    @ObservedObject private var routing = SettingsRouting.shared

    private var page: SettingsPage { SettingsPage(stored: pageId) }

    /// Saves what was typed first: a field that goes away with its page
    /// reports no lost focus.
    private func open(_ page: SettingsPage) {
        commitAll()
        pageId = page.rawValue
    }

    /// Whether the settings item could be read. Until it can, the window shows
    /// why and how to allow it (`SettingsUnavailableView`) instead of a form
    /// of defaults that would look like the user's.
    @ObservedObject private var access = SettingsAccess.shared
    /// The fields as they were loaded or last saved: only the ones changed
    /// since are written, and nothing while this is nil (the window never
    /// showed the user's values).
    @State private var loadedValues: SettingsFormValues?

    private var formValues: SettingsFormValues {
        SettingsFormValues(
            elevenLabsKey: elevenLabsKey,
            openRouterKey: openRouterKey,
            outputDir: outputDirPath,
            defaultModel: selectedModel,
            localServerURL: localServerURL,
            localServerKey: localServerKey,
            dictationModel: dictationModel,
            userName: userName,
            summaryModel: summaryModel,
            cleanUpModel: cleanUpModel,
            coverModel: coverModel
        )
    }

    private let height: CGFloat?

    /// A height only for pictures; the window's own can be changed by the user.
    init(height: CGFloat? = nil) {
        self.height = height
    }

    var body: some View {
        // A flat two-column layout — deliberately NOT a `NavigationSplitView`.
        // On macOS 26 a split view inside the Settings scene renders its sidebar
        // as a floating glass card under an empty toolbar band with a sidebar
        // toggle nobody needs (rejected on sight, 2026-09-20). System Settings
        // itself is a plain vibrant list beside a grouped form; so is this.
        // A ZStack, not a Group: what is attached to it stays when the two swap.
        ZStack {
            if access.isAvailable {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    VStack(spacing: 0) {
                        // A write the Keychain refused: said above every page.
                        SettingsWriteFailureNotice(access: access)
                            .padding([.horizontal, .top], KleothMetrics.spacingL)
                        detail(for: page)
                    }
                }
                .navigationTitle(page.title)
            } else {
                SettingsUnavailableView(access: access)
                    .navigationTitle("Settings")
            }
        }
        .modifier(SettingsWindowSize(height: height))
        .showsSettingsSheet()
        .onAppear {
            loadFromController()
            refreshModelStatus()
            // Make the Settings window ⌘-Tab-able too, and keep it counted so the
            // app doesn't drop out of the switcher when another window closes.
            AppActivation.shared.windowOpened()
        }
        // Commit any unsubmitted edits when the window goes away, and re-evaluate
        // whether the app should remain a regular (⌘-Tab) app.
        .onDisappear {
            commitAll()
            AppActivation.shared.windowClosed()
        }
        // The read got through while the window was open: every controller
        // reloaded first (`SettingsReload`), so the form fills from theirs.
        .onChange(of: access.isAvailable) { _, available in
            guard available else { return }
            loadFromController()
            Task { await refreshUsage() }
        }
        // Refresh the model catalog from the live feed (fail-soft; never throws).
        .task { await refreshModels() }
        // Fetch provider-reported usage (fail-soft; errors surface in-section).
        .task { await refreshUsage() }
        // The welcome window can change the name while this one is open. What
        // is being typed here is left alone.
        .onChange(of: controller.userName) { _, name in
            guard userName == loadedValues?.userName else { return }
            userName = name
            loadedValues?.userName = name
        }
        // Re-read on-device model status when a background download completes.
        .onChange(of: controller.modelDownloadProgress) { _, progress in
            if progress == nil { refreshModelStatus() }
        }
    }

    // MARK: - Sidebar + pages

    private var sidebar: some View {
        List(selection: Binding(get: { page }, set: { open($0 ?? .overview) })) {
            Section { label(.overview) }
            Section {
                ForEach(SettingsPage.allCases.filter { $0 != .overview }) { label($0) }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: 200)
        // The source-list vibrancy a split view's sidebar column would have
        // supplied; without it the list sits on the flat window grey.
        .background(SidebarMaterial().ignoresSafeArea())
    }

    private func label(_ page: SettingsPage) -> some View {
        Label(page.title, systemImage: page.symbol).tag(page)
    }

    private func detail(for page: SettingsPage) -> some View {
        ScrollViewReader { proxy in
            Form {
                content(of: page)
            }
            .formStyle(.grouped)
            .kleothSoftScrollEdge()
            // A request: the page first, then, a turn later (the new page's
            // form must exist), its section. One made while a sheet is open
            // is pending again once the sheet closes.
            .onAppear { followRequest(on: page, proxy: proxy) }
            .onChange(of: routing.pending) { _, _ in followRequest(on: page, proxy: proxy) }
        }
        .id(page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Another AI took over: the model fields are about it from now on.
        .onChange(of: controller.providerStatus) { _, _ in syncProviderModels() }
    }

    /// Follows a `SettingsRouting` request: switches to its page (which
    /// rebuilds the form) or, on it already, scrolls to its section.
    private func followRequest(on shown: SettingsPage, proxy: ScrollViewProxy) {
        guard let request = routing.pending else { return }
        guard request.page == shown else { return open(request.page) }
        routing.markHandled(request)
        guard let anchor = request.anchor else { return }
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(anchor, anchor: .top) }
        }
    }

    /// The provider each task resolves to (nil until the first status lands).
    private func resolvedProvider(_ task: AIProvider.Task) -> AIProvider? {
        guard let status = controller.providerStatus else { return nil }
        let result = task == .summary ? status.summary : status.dictation
        if case let .success(selection) = result { return selection.provider }
        return nil
    }

    private func models(for task: AIProvider.Task) -> SettingsModels {
        SettingsModels(
            row: AIModelRow(controller.providerStatus, pick: controller.settings.effectiveProviderSettings.pick, for: task),
            catalog: availableModels, server: serverModels, isRefreshing: isRefreshingModels)
    }

    /// The model ids the local server currently lists.
    private var serverModels: [String] {
        if case let .available(_, models)? = controller.providerStatus?.snapshot[.localServer] { return models }
        return []
    }

    /// Fills a task's model field when another AI does the task now. What was
    /// typed for the one before is written first, for that one.
    private func syncProviderModels() {
        if let model = storedModel(.summary), model.owner != summaryModel.owner {
            commit([.summaryModel])
            summaryModel = model
            commit([.summaryModel])
        }
        if let model = storedModel(.dictation), model.owner != cleanUpModel.owner {
            commit([.cleanUpModel])
            cleanUpModel = model
            commit([.cleanUpModel])
        }
    }

    /// The model stored for the AI that does `task` now; nil without one, and
    /// for OpenRouter. Read from the STORED provider settings, never from
    /// `effectiveProviderSettings`: that one seeds OpenRouter's models from
    /// the `default_model` and `dictation_model` keys, and writing those into
    /// `ai_models` would pin one on an AI that never had it.
    private func storedModel(_ task: AIProvider.Task) -> SettingsFormValues.Model? {
        guard let provider = resolvedProvider(task), provider != .openRouter else { return nil }
        return .init(owner: provider.rawValue, text: controller.settings.providerSettings.model(for: task, on: provider))
    }

    /// The covers' engine picker: the image model typed for the old engine is
    /// written for it, then the field shows what the new one has stored.
    private var pickedCoverEngine: Binding<String> {
        Binding(get: { coverEngine }, set: { engine in
            commit([.coverModel])
            coverEngine = engine
            coverModel = storedCoverModel(engine)
            commit([.coverModel])
        })
    }

    /// `text` is the stored override, empty for the engine's own default.
    private func storedCoverModel(_ engine: String) -> SettingsFormValues.Model {
        let stored = CoverEngine(rawValue: engine).flatMap { controller.settings.coverSettings.models[$0] }
        return .init(owner: engine, text: stored ?? "")
    }

    @ViewBuilder
    private func content(of page: SettingsPage) -> some View {
        switch page {
        case .overview:
            SettingsOverviewSection()
        case .general:
            SettingsGeneralPage(
                userName: $userName, inputDeviceId: $inputDeviceId, inputDevices: $inputDevices,
                folder: outputDirPath, tally: outputTally, changeFolder: chooseFolder, save: save)
        case .meetings:
            SettingsMeetingsPage(
                language: $transcriptionLanguage, autoTranscribe: $autoTranscribe,
                model: SpeechModelStatus(
                    isDownloaded: modelDownloaded, sizeBytes: modelSizeBytes, progress: controller.modelDownloadProgress))
        case .summaries:
            SettingsSummariesPage(
                models: models(for: .summary), selectedModel: $selectedModel, providerModel: $summaryModel.text,
                refreshModels: { Task { await refreshModels() } }, dictionaryText: $dictionaryText,
                coverEngine: pickedCoverEngine, coverAutomatic: $coverAutomatic, coverStyle: $coverStyle,
                coverModel: $coverModel.text)
        case .dictation:
            SettingsDictationPage(
                models: models(for: .dictation), dictationModel: $dictationModel, providerModel: $cleanUpModel.text,
                dictionaryText: $dictionaryText, elevenLabsKey: $elevenLabsKey, save: save)
        case .aiAndKeys:
            SettingsAIAndKeysPage(
                aiProvider: $aiProvider, localServerURL: $localServerURL, localServerKey: $localServerKey,
                elevenLabsKey: $elevenLabsKey, openRouterKey: $openRouterKey,
                usage: usage, refreshUsage: { Task { await refreshUsage() } }, save: save)
        case .automations:
            SettingsAutomationsPage()
        case .permissions:
            SettingsPermissionsPage()
        }
    }

    // MARK: - Folder and usage

    /// The output footer's live "N meetings · X on disk"; nil until at least
    /// one folder size is known (they're computed in the background).
    private var outputTally: String? {
        let meetings = controller.recentMeetings
        let bytes = meetings.compactMap(\.sizeBytes).reduce(0, +)
        guard let size = MeetingFormat.fileSize(bytes) else { return nil }
        let count = meetings.count == 1 ? "1 meeting" : "\(meetings.count) meetings"
        return "\(count) · \(size) on disk"
    }

    /// Fetches usage from each configured provider. Fail-soft per provider: one
    /// failing (offline, revoked key) doesn't hide the other; errors surface as
    /// a quiet caption. Keys go only into request headers and are never logged.
    private func refreshUsage() async {
        // The keys are the user's only once the settings were read.
        guard access.isAvailable else { return }
        // The covers tally is local, cheap and synchronous (one small
        // `cover.json` read per meeting), so it runs ahead of the key guard.
        // Its row still shows only beside the provider rows: covers cost money
        // only on OpenRouter, which needs a key anyway.
        usage.covers = CoverStore().tally(
            meetingDirs: controller.recentMeetings.map(\.directory),
            since: Date().addingTimeInterval(-30 * 86_400)
        )
        // "Your prompt" answers (design 2026-12-08 §4): the same kind of
        // local tally, one small `prompt-answer.json` per meeting.
        usage.prompt = AfterMeetingPrompt.tally(
            meetingDirs: controller.recentMeetings.map(\.directory),
            since: Date().addingTimeInterval(-30 * 86_400)
        )
        // A demo picture's key is invented: it never leaves the Mac.
        guard SettingsUsage.hasKeys(elevenLabs: elevenLabsKey, openRouter: openRouterKey), !DemoMode.isOn else { return }
        usage.isLoading = true
        defer { usage.isLoading = false }
        usage.error = nil

        let transport = URLSessionTransport()
        var errors: [String] = []

        let elevenKey = elevenLabsKey.trimmingCharacters(in: .whitespaces)
        if !elevenKey.isEmpty {
            do {
                usage.elevenLabs = try await ElevenLabsUsageClient(apiKey: elevenKey, transport: transport).fetch()
            } catch ProviderUsageError.httpStatus(401) {
                // A key scoped to Speech-to-Text only (no "User" read permission)
                // can transcribe fine but can't report usage — verified live.
                errors.append("ElevenLabs: the API key needs the “User” read permission to report usage")
            } catch {
                errors.append("ElevenLabs: \(Self.shortError(error))")
            }
        }

        let routerKey = openRouterKey.trimmingCharacters(in: .whitespaces)
        if !routerKey.isEmpty {
            do {
                usage.openRouter = try await OpenRouterUsageClient(apiKey: routerKey, transport: transport).fetch()
            } catch {
                errors.append("OpenRouter: \(Self.shortError(error))")
            }
        }

        usage.error = errors.isEmpty ? nil : errors.joined(separator: " · ")
    }

    /// Compact, user-facing error text (no raw error dumps in the form).
    private static func shortError(_ error: Error) -> String {
        if case let ProviderUsageError.httpStatus(code) = error {
            return code == 401 ? "key rejected (HTTP 401)" : "HTTP \(code)"
        }
        return error.localizedDescription
    }

    // MARK: - Model catalog

    /// Fetches the live, filtered model catalog (fail-soft) and updates the
    /// picker. Keeps the current selection present and shows a spinner while in
    /// flight. Safe to call repeatedly (Refresh button + initial `.task`).
    private func refreshModels() async {
        // A demo launch (the smoke test) fetches nothing and writes no catalog
        // cache into `~/.config/kleoth`: the picker keeps its curated seed.
        guard !DemoMode.isOn else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }

        let catalog = ModelCatalog()
        // `fetch` never throws: offline/non-2xx/bad-JSON falls back to a fresh
        // disk cache, else the curated list. Both picker selections are pinned,
        // so neither the summary model nor the dictation polish model can vanish
        // from its picker and silently reset.
        let models = await catalog.fetch(
            transport: URLSessionTransport(),
            keepingAll: [selectedModel, dictationModel]
        )
        availableModels = models
    }

    // MARK: - On-device model status

    /// Reads the on-device model's on-disk status (cheap — a directory listing).
    private func refreshModelStatus() {
        let info = LocalTranscriber.cachedModelInfo()
        modelDownloaded = info.downloaded
        modelSizeBytes = info.sizeBytes
    }

    // MARK: - Loading / committing

    private func loadFromController() {
        // Nothing to show of the user's until the settings were read (the
        // window shows why), and so nothing `commitAll()` may write back.
        guard access.isAvailable else {
            loadedValues = nil
            return
        }
        elevenLabsKey = controller.credentials.elevenLabsKey ?? ""
        openRouterKey = controller.credentials.openRouterKey ?? ""
        userName = controller.userName
        outputDirPath = controller.settings.outputDir.path
        selectedModel = controller.settings.defaultModel
        transcriptionLanguage = controller.settings.transcriptionLanguage ?? "auto"
        autoTranscribe = controller.settings.autoTranscribe
        dictationModel = dictation.dictationModel
        dictionaryText = PersonalDictionaryStore.render(dictation.dictionaryTerms())
        loadedDictionaryText = dictionaryText
        inputDevices = InputDevices.list()
        inputDeviceId = dictation.inputDeviceId ?? ""
        aiProvider = controller.settings.providerSettings.pick?.rawValue ?? "auto"
        localServerURL = controller.settings.providerSettings.localServerURL.absoluteString
        localServerKey = controller.settings.providerSettings.localServerKey ?? ""
        summaryModel = storedModel(.summary) ?? .init()
        cleanUpModel = storedModel(.dictation) ?? .init()
        // Meeting covers. The model field shows the stored override, never the
        // engine's default (that is its placeholder).
        let covers = controller.settings.coverSettings
        coverEngine = covers.engineStorageValue
        coverAutomatic = covers.automatic
        coverStyle = covers.styleStorageValue
        coverModel = storedCoverModel(coverEngine)

        // Migrate a stored model whose provider 404s with OpenRouter's no-train
        // setting on (e.g. the obsolete "openai/gpt-4.1-mini") or that has
        // simply been retired upstream, and PERSIST it so it stops reappearing.
        // `AppConfig.migrating` already rewrites it in memory on every load;
        // this is the one place the Keychain itself gets cleaned up.
        if Self.needsModelMigration(selectedModel) {
            selectedModel = ModelCatalog.defaultModel
            controller.updateDefaultModel(selectedModel)
        }
        // The polish slot also retires former polish defaults that are merely
        // slow (`DictationDefaults.retiredPolishModels`), not just dead ones.
        let migratedPolish = Self.isBlockedModel(dictationModel)
            ? DictationDefaults.polishModel
            : DictationDefaults.migratingPolishModel(dictationModel)
        if migratedPolish != dictationModel {
            dictationModel = migratedPolish
            dictation.setDictationModel(dictationModel)
        }

        // Seed the picker synchronously for first paint / offline; `.task` then
        // refreshes from the live feed. The filter keeps the default + both
        // current selections.
        availableModels = ModelCatalog.filtered(
            from: ModelCatalog.curatedFallback,
            keepingAll: [selectedModel, dictationModel]
        )
        // What the window shows now is the user's: the baseline of every save.
        loadedValues = formValues
    }

    /// Whether a stored slug must be rewritten: its provider prefix 404s under
    /// the no-train policy, or `ModelCatalog` maps it away as retired. The
    /// prefix list stays — it also covers slugs `retiredModels` doesn't name.
    private static func needsModelMigration(_ slug: String) -> Bool {
        isBlockedModel(slug) || ModelCatalog.migrating(slug) != slug
    }

    /// Whether `slug`'s provider prefix is one that 404s under the no-train policy.
    private static func isBlockedModel(_ slug: String) -> Bool {
        blockedProviderPrefixes.contains { slug.hasPrefix($0) }
    }

    private func save(_ field: SettingsFormValues.Field) { commit([field]) }

    /// Writes everything edited and not saved yet, before the page changes and
    /// when the window closes (design 2026-12-09-settings-unavailable §E).
    private func commitAll() {
        commit(SettingsFormValues.Field.allCases)
        // Whatever the dictionary editor's 0.5 s wait has not written, and only
        // after an edit (see `loadedDictionaryText`).
        if loadedValues != nil, dictionaryText != loadedDictionaryText {
            dictation.saveDictionaryTerms(PersonalDictionaryStore.parse(text: dictionaryText))
            loadedDictionaryText = dictionaryText
        }
    }

    /// Writes those of `fields` that were edited since they were loaded or
    /// last saved. A field nobody touched is never written back: a value held
    /// in memory (config.json's key, an empty field) never replaces what the
    /// settings item stores.
    private func commit(_ fields: [SettingsFormValues.Field]) {
        let current = formValues
        let (write, baseline) = SettingsFormValues.commit(fields, current: current, baseline: loadedValues)
        write.forEach { store($0, of: current) }
        loadedValues = baseline
    }

    private func store(_ field: SettingsFormValues.Field, of values: SettingsFormValues) {
        switch field {
        case .elevenLabsKey: controller.updateElevenLabsKey(values.elevenLabsKey)
        case .openRouterKey: controller.updateOpenRouterKey(values.openRouterKey)
        case .outputDir: controller.updateOutputDir(values.outputDir)
        case .defaultModel: controller.updateDefaultModel(values.defaultModel)
        case .localServerURL: controller.updateLocalServerURL(values.localServerURL)
        case .localServerKey: controller.updateLocalServerKey(values.localServerKey)
        case .dictationModel: dictation.setDictationModel(values.dictationModel)
        case .userName: controller.updateUserName(values.userName)
        case .summaryModel: store(values.summaryModel, for: .summary)
        case .cleanUpModel: store(values.cleanUpModel, for: .dictation)
        case .coverModel:
            guard let engine = CoverEngine(rawValue: values.coverModel.owner), engine.takesModel else { return }
            let model = values.coverModel.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // The field saves itself on Return.
            guard model != controller.settings.coverSettings.models[engine] ?? "" else { return }
            controller.updateCoverModel(model, for: engine)
        }
    }

    /// Writes a model for the AI it was typed for, which need not be the one
    /// in use now. A pick, and Return, saved it already (`ProviderModelField`).
    private func store(_ model: SettingsFormValues.Model, for task: AIProvider.Task) {
        guard let provider = AIProvider(rawValue: model.owner), provider.modelChoice != .fixed else { return }
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != controller.settings.providerSettings.model(for: task, on: provider) else { return }
        controller.updateProviderModel(text, for: task, on: provider)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            outputDirPath = url.path
            save(.outputDir)
        }
    }
}

/// The window's size (tried on macOS 26.6): 780 wide, its height the user's
/// between 560 and 900. SwiftUI takes `.resizable` out of a Settings window
/// unless it is asked for; macOS 14 has no way to ask, so 720 stays 720 there.
private struct SettingsWindowSize: ViewModifier {
    /// Only for pictures; nil in the Settings window.
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(width: 780, height: height)
        } else if #available(macOS 15, *) {
            content
                .frame(width: 780)
                .frame(minHeight: 560, maxHeight: 900)
                .windowResizeBehavior(.enabled)
        } else {
            content.frame(width: 780, height: 720)
        }
    }
}

// MARK: - What the pages get

/// Saves one field of the window if it was edited.
typealias SettingsSave = (SettingsFormValues.Field) -> Void

/// A task's AI with the models to pick from.
struct SettingsModels {
    var row: AIModelRow
    /// OpenRouter's catalog, both models in use always in it.
    var catalog: [String]
    /// What the local server lists.
    var server: [String]
    var isRefreshing: Bool
}

/// The on-device transcription model.
struct SpeechModelStatus {
    var isDownloaded: Bool
    var sizeBytes: Int64
    /// 0 to 1 while it downloads.
    var progress: Double?
}

/// Account usage as the providers report it, and what Kleoth adds up itself:
/// covers and "Your prompt" answers of the last 30 days that cost something.
struct SettingsUsage {
    var elevenLabs: ElevenLabsUsage?
    var openRouter: OpenRouterCredits?
    var error: String?
    var isLoading = false
    var covers: CoverTally?
    var prompt: AfterMeetingPromptTally?

    /// Whether there is a key to ask a provider with.
    static func hasKeys(elevenLabs: String, openRouter: String) -> Bool {
        [elevenLabs, openRouter].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// The sidebar's vibrant source-list backdrop (`NSVisualEffectView` with the
/// `.sidebar` material, behind-window blending) — what AppKit draws under a
/// split view's sidebar column, wrapped so a plain `HStack` gets the same look.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        if #available(macOS 26, *) {
            // Solid: the see-through backdrop of an active window leaves the
            // grey selection of an unfocused list almost invisible.
            view.state = .inactive
        } else {
            view.state = .followsWindowActiveState
        }
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension RecordingController {
    /// The AI that gets what `task` sends, for the captions that name it. A
    /// pick that can do the task always gets it (`ProviderResolver`), so it is
    /// named at once, also while its state is still being looked up; without
    /// one, what the lookup came to. `settings` publishes nothing itself, but
    /// a pick that changes the name also changes `providerStatus`, which does.
    func aiInUse(_ task: AIProvider.Task) -> AIInUse {
        let pick = settings.effectiveProviderSettings.pick
        if let pick, pick.supports(task) { return .named(pick) }
        return AIInUse(task == .summary ? providerStatus?.summary : providerStatus?.dictation, pick: pick, for: task)
    }
}
