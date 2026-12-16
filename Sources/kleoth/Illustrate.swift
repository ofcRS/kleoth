import ArgumentParser
import Foundation
import KleothCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - illustrate

/// Draws covers for meetings that already have a summary (design doc
/// 2026-09-24 §3.7). It is the backfill the app never does on its own, and the
/// live probe for the cover pipeline: the app package has no test target, so
/// the scene step, every image engine and the History wording are exercised
/// end to end here, through the same `CoverDrawing` the app uses.
struct Illustrate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Draw a cover picture for summarized meetings."
    )

    @Argument(help: "One or more meeting folders; each needs a summary.json.")
    var meetingDirs: [String]

    @Option(name: .long, help: "Image engine: local, codex or openrouter. Defaults to cover_engine in config.json.")
    var engine: String?

    @Option(name: .long, help: "Image model (defaults to cover_models, else the engine's own default). Codex takes none.")
    var model: String?

    @Option(name: .long, help: "Look: \(Illustrate.styleNames). Defaults to cover_style in config.json, else random.")
    var style: String?

    @Option(name: .long, help: "Scene provider: openrouter, local, claude-code or codex. Defaults to settings / auto-detection.")
    var provider: String?

    @Flag(name: .long, help: "Replace an existing cover (the old picture goes to the Trash), or draw one that was skipped or removed.")
    var force: Bool = false

    @Flag(name: .long, help: "Run only the scene step: print the look, the scene and the image prompt, write nothing. Runs on meetings that already have a cover too.")
    var dryRun: Bool = false

    func run() async throws {
        // Every choice that needs no provider is settled first, so a typo or
        // Covers → Off fails before anything is detected or called.
        let settings = Settings.load()
        let credentials = Credentials.resolve(projectDir: illustrateCurrentDirectoryURL())
        let coverSettings = settings.coverSettings

        let engine: CoverEngine
        if let raw = self.engine {
            guard let parsed = CoverEngine(rawValue: raw.lowercased()) else {
                throw illustrateFail("Unknown engine '\(raw)'. Use local, codex or openrouter.")
            }
            engine = parsed
        } else if let configured = coverSettings.engine {
            engine = configured
        } else {
            // A config state, not a bad argument: exit 1 with no usage line,
            // as `summarize` does for a missing key.
            illustratePrintError("Error: Covers are off in ~/.config/kleoth/config.json — pass --engine local|codex|openrouter.")
            throw ExitCode.failure
        }
        let model = self.model ?? coverSettings.model(for: engine)

        // An explicit `--style random` wins over a look pinned in config.json;
        // only an absent `--style` falls back to the config.
        let style: CoverStyle?
        if let raw = self.style {
            let name = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
            if name == CoverSettings.randomStyleValue || name == "auto" {
                style = nil
            } else if let parsed = CoverStyle(rawValue: name) {
                style = parsed
            } else {
                throw illustrateFail("Unknown look '\(raw)'. Use \(Self.styleNames).")
            }
        } else {
            style = coverSettings.style
        }

        var pick: AIProvider?
        if let provider {
            guard let parsed = AIProvider.parse(provider), parsed != .appleOnDevice else {
                throw illustrateFail("Unknown provider '\(provider)'. Use openrouter, local, claude-code or codex.")
            }
            pick = parsed
        }

        // The per-folder skips need no provider either: a run whose folders
        // are all skipped never detects, builds or calls anything.
        let store = CoverStore()
        var pending: [(path: String, dir: URL)] = []
        for path in meetingDirs {
            let dir = URL(fileURLWithPath: path)
            if let skip = skipReason(for: dir, store: store) {
                print("\(path): skipped — \(skip)")
            } else {
                pending.append((path, dir))
            }
        }
        guard !pending.isEmpty else { return }

        let bootstrap = await ProviderBootstrap.select(task: .summary, pick: pick, settings: settings, credentials: credentials)
        var factory: ProviderFactory
        let selection: ProviderFactory.Selection
        switch bootstrap {
        case let .success(made):
            (factory, selection) = (made.factory, made.selection)
        case let .failure(error):
            illustratePrintError("Error: \(error.localizedDescription)")
            throw ExitCode.failure
        }
        // The scene call gets the fail-fast transport so offline reads "No internet connection" (spec §5); summaries keep the waiting one.
        factory.transport = CoverEngineFactory.cloudTransport
        let planner = CoverPlanner(
            sceneWriter: CoverSceneWriter(client: try factory.client(for: selection.provider), model: selection.model))
        illustratePrintError("Scene via \(selection.provider.displayName) · \(selection.model.isEmpty ? "default model" : selection.model)")

        if dryRun {
            var failed = false
            for (path, dir) in pending {
                do {
                    printPlan(try await planner.plan(meetingDir: dir, style: style), path: path)
                } catch {
                    illustratePrintError("\(path): failed — \(CoverDrawing.reason(for: error, engine: engine))")
                    failed = true
                }
            }
            if failed { throw ExitCode.failure }
            return
        }

        let generator: any CoverImageGenerating
        do {
            generator = try CoverEngineFactory(
                settings: settings, credentials: credentials, runner: FoundationProcessRunner(), locator: .standard,
                cloudTransport: CoverEngineFactory.cloudTransport, localTransport: CoverEngineFactory.localTransport
            ).generator(for: engine)
        } catch {
            illustratePrintError("Error: \(error.localizedDescription)")
            throw ExitCode.failure
        }

        let drawing = CoverDrawing(
            planner: planner, sceneProvider: selection.provider, generator: generator, store: store,
            trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        )
        var failed = false
        for (path, dir) in pending {
            do {
                let outcome = try await drawing.draw(
                    CoverDrawing.Request(meetingDir: dir, engine: engine, model: model, style: style)
                )
                print("\(path): \(describe(outcome, in: dir, engine: engine, model: model, store: store))")
            } catch {
                illustratePrintError("\(path): failed — \(CoverDrawing.reason(for: error, engine: engine))")
                failed = true
            }
        }
        if failed { throw ExitCode.failure }
    }

    // MARK: - Private

    /// Why `dir` is left alone, or nil when it needs a cover. Without
    /// `--force`, a record of `skipped` or `removed` counts as a cover: both
    /// are a decision the app honours, and so does the CLI. `--dry-run` is
    /// exempt from that check: it writes nothing, and a meeting that already
    /// has a cover is the natural one to tune the prompts on.
    private func skipReason(for dir: URL, store: CoverStore) -> String? {
        guard illustrateIsDirectory(dir) else { return "not a directory" }
        guard store.hasSummary(in: dir) else { return "no summary" }
        if !force && !dryRun {
            let state = store.record(in: dir)?.state
            if store.imageURL(in: dir) != nil || state == .skipped || state == .removed {
                return "has a cover — use --force"
            }
        }
        return nil
    }

    private static let styleNames =
        ([CoverSettings.randomStyleValue] + CoverStyle.allCases.map(\.rawValue)).joined(separator: ", ")

    /// `--dry-run`: what `draw` would hand the image engine, nothing written.
    private func printPlan(_ plan: CoverPlan, path: String) {
        let scene = plan.scene
        print("\(path):")
        print("  sensitive: \(scene.sensitive)")
        print("  look: \(scene.style.displayName)")
        guard !scene.sensitive else { return }
        if let subject = scene.subject { print("  subject: \(subject)") }
        for topic in scene.topics {
            let share = topic.share.map { " (\($0) %)" } ?? "", word = topic.word.map { " [\($0)]" } ?? ""
            print("  topic: \(topic.topic)\(share) = \(topic.icon)\(word)")
        }
        print("  hero: \(scene.hero)")
        if plan.cost > 0 { print("  scene cost: \(String(format: "$%.4f", plan.cost))") }
        print("  prompt: \(CoverPrompt.imagePrompt(for: scene))")
    }

    /// The one line per meeting (§3.7), e.g. `drew cover.jpg — Film poster ·
    /// OpenRouter google/gemini-3.1-flash-lite-image · 7.4 s · $0.0341`.
    private func describe(
        _ outcome: CoverDrawing.Outcome, in dir: URL, engine: CoverEngine, model: String, store: CoverStore
    ) -> String {
        switch outcome {
        case let .drawn(record):
            let style = record.style.map(CoverStyle.displayName(forStored:)) ?? "?"
            let engineName = engine.takesModel && !model.isEmpty ? "\(engine.displayName) \(model)" : engine.displayName
            let seconds = String(format: "%.1f", record.seconds ?? 0)
            let cost = record.cost.map { String(format: "$%.4f", $0) } ?? "free"
            return "drew cover.jpg — \(style) · \(engineName) · \(seconds) s · \(cost)"
        case .skipped:
            // `draw`'s own rule: the skip is written only when there is no
            // picture. Under --force a meeting that had one keeps it, record
            // and all (§5).
            let written = store.imageURL(in: dir) == nil
            return "skipped — the meeting looked personal " + (written ? "(cover.json: skipped)" : "(the existing cover was kept)")
        }
    }
}

// MARK: - File-private helpers

// `Kleoth.swift`'s helpers are private to that file; these are this file's copies.

/// Prints a message to standard error.
private func illustratePrintError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// Errors surfaced directly to the user with a clean message + nonzero exit.
private func illustrateFail(_ message: String) -> Error {
    ValidationError(message)
}

/// The current working directory as a URL, used as the project dir for
/// credential resolution.
private func illustrateCurrentDirectoryURL() -> URL {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}

/// Returns true if `url` points at an existing directory.
private func illustrateIsDirectory(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    return exists && isDir.boolValue
}
