import ArgumentParser
import Foundation
import KleothCore

// `kleoth actions status|run|test`: the after-meeting actions, headless
// (design docs/plans/2026-12-06-after-meeting.md §9). The settings are
// config.json's (`after_meeting_*`); the app's own live in its Keychain item.

struct ActionsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "actions",
        abstract: "What Kleoth does after a meeting: see each meeting's actions, run one by hand, test a command.",
        discussion: """
        Settings come from ~/.config/kleoth/config.json (after_meeting_* keys); the options below override them \
        for one run. Reminders run only in the app, which holds the access to them.
        """,
        subcommands: [Status.self, Run.self, Test.self]
    )

    // MARK: - status

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the after-meeting actions of one meeting, or of every meeting that has any."
        )

        @Argument(help: "A meeting: folder name, unique prefix, or path. Default: every meeting with actions.")
        var meeting: String?

        @OptionGroup var library: LibraryOptions

        @Flag(name: .long, help: "Only meetings with a failed action.")
        var failed: Bool = false

        @Flag(name: .long, help: "Print JSON (actions.json's entries as stored).")
        var json: Bool = false

        func run() throws {
            var items: [AfterMeetingScan.Item]
            if let meeting {
                let listing = try ActionsCLI.resolve(meeting, in: library)
                let record = AfterMeetingStore().load(in: listing.directory)
                items = [AfterMeetingScan.Item(directory: listing.directory, record: record)]
            } else {
                try library.validateFolder()
                items = AfterMeetingScan.scan(root: library.root).reversed()    // newest first
            }
            if failed { items = items.filter { !$0.record.failedActions.isEmpty } }

            if json {
                let encoder = AfterMeetingStore.encoder
                let meetings: [[String: Any]] = try items.map { item in
                    var actions: [String: Any] = [:]
                    for (action, entry) in item.record.entries {
                        actions[action.rawValue] = try JSONSerialization.jsonObject(with: encoder.encode(entry))
                    }
                    return ["id": item.directory.lastPathComponent, "directory": item.directory.path, "actions": actions]
                }
                let data = try JSONSerialization.data(withJSONObject: ["meetings": meetings],
                                                      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                print(String(decoding: data, as: UTF8.self))
                return
            }
            if items.isEmpty || items.allSatisfy({ $0.record.isEmpty }) {
                LibraryFormat.stderr(meeting == nil ? "No meeting has after-meeting actions\(failed ? " that failed" : "")."
                                                    : "No after-meeting action has run for this meeting.")
                return
            }
            for (index, item) in items.enumerated() {
                if index > 0 { print("") }
                let title = MeetingLibrary(root: item.directory.deletingLastPathComponent())
                    .listing(at: item.directory)?.title ?? item.directory.lastPathComponent
                print("\(LibraryFormat.boldOn)\(item.directory.lastPathComponent)\(LibraryFormat.boldOff)  \(title)")
                for action in AfterMeetingAction.runOrder {
                    // An old "not set" failure did nothing: not listed (it stays in --json, as stored).
                    guard let entry = item.record[action], !entry.isSetupFailure else { continue }
                    print("  \(action.title.padding(toLength: 13, withPad: " ", startingAt: 0)) \(AfterMeetingScan.describe(entry))")
                }
            }
        }
    }

    // MARK: - run

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run after-meeting actions on one meeting now, once, and record them like Run again in the app.",
            discussion: """
            Without --action: every action that is on in config.json. One attempt each, no waiting and no \
            retry left behind: a failure worth retrying is recorded as failed, to run again by hand, and \
            exits 75. With a summary from an earlier transcript nothing runs or is recorded, and it exits 75. \
            Exit status: 0 all done, 75 one is worth running again later, 1 one failed.
            """
        )

        @Argument(help: "The meeting: folder name, unique prefix, or path.")
        var meeting: String

        @Option(name: .long, parsing: .upToNextOption, help: ArgumentHelp(
            "Which actions: notes, webhook, agent, prompt, command (repeatable). Default: every one that is on.", valueName: "id"))
        var action: [String] = []

        @Option(name: .long, help: ArgumentHelp("The command to run (overrides after_meeting_command_path).", valueName: "path"))
        var command: String?

        @Option(name: .long, help: ArgumentHelp("The command's timeout in seconds (5–3600).", valueName: "seconds"))
        var timeout: Int?

        @Option(name: .long, help: ArgumentHelp("The notes folder (overrides after_meeting_notes_folder).", valueName: "path"))
        var notesFolder: String?

        @OptionGroup var library: LibraryOptions

        func validate() throws {
            for id in action {
                guard let parsed = AfterMeetingAction(rawValue: id) else {
                    throw ValidationError("Unknown action “\(id)”: use notes, webhook, agent, prompt or command.")
                }
                if parsed == .reminders {
                    throw ValidationError("Reminders run only in the Kleoth app, which holds the access to them: use Run again on the meeting page.")
                }
            }
            if let timeout, !AfterMeetingSettings.timeoutRange.contains(timeout) {
                throw ValidationError("--timeout must be 5–3600 seconds.")
            }
        }

        func settings(base: AfterMeetingSettings) -> AfterMeetingSettings {
            var settings = base
            if let command { settings.commandPath = command }
            if let timeout { settings.commandTimeoutSeconds = timeout }
            if let notesFolder { settings.notesFolder = notesFolder }
            return settings
        }

        /// The actions to run, in run order: the named ones, else every one
        /// that is on AND has what it needs (design 2026-12-08 §2), but Reminders.
        func actions(settings: AfterMeetingSettings, liveCheck: LiveCheckSettings = LiveCheckSettings()) -> [AfterMeetingAction] {
            let named = action.compactMap(AfterMeetingAction.init(rawValue:))
            let chosen = named.isEmpty
                ? AfterMeetingSetup(settings: settings, liveCheck: liveCheck).readyActions.filter { $0 != .reminders } : named
            return AfterMeetingAction.runOrder.filter(chosen.contains)
        }

        /// Why a NAMED action cannot run (what it lacks), one line each; the
        /// run is refused before anything is written. Empty when all can.
        func unready(settings: AfterMeetingSettings, liveCheck: LiveCheckSettings = LiveCheckSettings()) -> [String] {
            let setup = AfterMeetingSetup(settings: settings, liveCheck: liveCheck)
            return AfterMeetingAction.runOrder.compactMap { action in
                guard self.action.contains(action.rawValue), let need = setup.missing(action) else { return nil }
                return "\(action.title) \(need.lowercasedFirst): \(ActionsCLI.fix(for: action))."
            }
        }

        /// The actions on in config.json that are skipped for lack of a
        /// value (no --action), one line each, for the run's stderr.
        func skipped(settings: AfterMeetingSettings, liveCheck: LiveCheckSettings = LiveCheckSettings()) -> [String] {
            guard action.isEmpty else { return [] }
            let setup = AfterMeetingSetup(settings: settings, liveCheck: liveCheck)
            return AfterMeetingAction.runOrder.compactMap { action in
                guard action != .reminders, let need = setup.readiness(action).hint else { return nil }
                return "\(action.title) is on but \(need.lowercasedFirst) (\(ActionsCLI.valueKey(for: action)))."
            }
        }

        func run() async throws {
            let listing = try ActionsCLI.resolve(meeting, in: library)
            let stored = Settings.load()
            let settings = settings(base: stored.afterMeeting)
            // "Your agent" goes over Check that's connection (live_check_* keys).
            let liveCheck = stored.liveCheck
            let refused = unready(settings: settings, liveCheck: liveCheck)
            guard refused.isEmpty else { throw ValidationError(refused.joined(separator: "\n")) }
            for line in skipped(settings: settings, liveCheck: liveCheck) { LibraryFormat.stderr(line) }
            let chosen = actions(settings: settings, liveCheck: liveCheck)
            guard !chosen.isEmpty else {
                throw ValidationError("No action is ready in config.json: name one with --action (notes, webhook, agent, prompt, command).")
            }
            let engine = AfterMeetingEngine(
                settings: settings, promptBackend: { try await ActionsCLI.promptBackend() },
                agentLink: .ssh(connection: liveCheck, runner: AfterMeetingCommand.runner))
            let worst = try await perform(chosen, in: listing.directory, engine: engine)
            if worst != 0 { throw ExitCode(worst) }
        }

        /// One attempt of each of `actions` in `dir`, printed; the exit status
        /// (0 all done, 75 one is to be retried, 1 one failed). Nothing is
        /// left pending for the app to retry with ITS settings (review item 5):
        /// a "later" is recorded as failed, to run again by hand, and exits 75.
        func perform(_ actions: [AfterMeetingAction], in dir: URL, engine: AfterMeetingEngine) async throws -> Int32 {
            var worst: Int32 = 0
            for action in actions {
                let attempt: AfterMeetingEngine.Attempt
                do {
                    attempt = try await engine.runByHand(action, in: dir, retries: false)
                } catch {
                    throw ValidationError("Couldn't write actions.json in \(dir.path): \(error.localizedDescription)")
                }
                switch attempt {
                case .runningElsewhere:
                    LibraryFormat.stderr("\(action.title): an action is running on this meeting elsewhere (the app?): try again later.")
                    if worst == 0 { worst = 75 }
                case .waitsForSummary:
                    LibraryFormat.stderr("\(action.title): not run, the summary is from the earlier transcript: summarize the meeting again first.")
                    if worst == 0 { worst = 75 }
                case .nothingPending:
                    LibraryFormat.stderr("\(action.title): the meeting folder is gone.")
                    worst = 1
                case .ran(let entry, let wouldRetry):
                    print("\(action.title): \(AfterMeetingScan.describe(entry))")
                    if wouldRetry {
                        if worst == 0 { worst = 75 }
                    } else if entry.state != .done {
                        worst = 1    // a failure outranks a retry
                    }
                }
            }
            return worst
        }
    }

    // MARK: - test

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run the command once on an invented sample meeting in a temporary folder (KLEOTH_TEST=1).",
            discussion: "The program runs for real; the sample folder is deleted afterwards. Exit status: as `run`."
        )

        @Option(name: .long, help: ArgumentHelp("The command (default: after_meeting_command_path).", valueName: "path"))
        var command: String?

        @Option(name: .long, help: ArgumentHelp("Timeout in seconds (5–3600).", valueName: "seconds"))
        var timeout: Int?

        func validate() throws {
            if let timeout, !AfterMeetingSettings.timeoutRange.contains(timeout) {
                throw ValidationError("--timeout must be 5–3600 seconds.")
            }
        }

        func run() async throws {
            var settings = Settings.load().afterMeeting
            if let command { settings.commandPath = command }
            if let timeout { settings.commandTimeoutSeconds = timeout }
            let outcome = await AfterMeetingSample.testCommand(settings: settings)
            switch outcome {
            case .done(let detail):
                print("Done\(detail.map { " — \($0)" } ?? "")")
            case .transient(let line, _):
                print("Would be tried again — \(line)")
                throw ExitCode(75)
            case .permanent(let line):
                print("Failed — \(line)")
                throw ExitCode(1)
            }
        }
    }
}

private extension String {
    /// "Needs a folder" → "needs a folder", to sit inside a sentence.
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

enum ActionsCLI {
    /// The config.json key that holds what `action` needs.
    static func valueKey(for action: AfterMeetingAction) -> String {
        switch action {
        case .notes: AfterMeetingSettings.Key.notesFolder
        case .reminders: AfterMeetingSettings.Key.reminders
        case .webhook: AfterMeetingSettings.Key.webhookURL
        case .agent: "\(LiveCheckSettings.Key.host), \(LiveCheckSettings.Key.project) or \(AfterMeetingSettings.Key.agentThread)"
        case .prompt: AfterMeetingSettings.Key.promptText
        case .command: AfterMeetingSettings.Key.commandPath
        }
    }

    /// How to give `action` what it needs from the command line.
    static func fix(for action: AfterMeetingAction) -> String {
        switch action {
        case .notes: "set \(valueKey(for: action)) in config.json or pass --notes-folder"
        case .command: "set \(valueKey(for: action)) in config.json or pass --command"
        case .reminders: "Reminders run only in the Kleoth app"
        case .webhook, .prompt: "set \(valueKey(for: action)) in config.json"
        case .agent: "set \(LiveCheckSettings.Key.host) and \(LiveCheckSettings.Key.project) (or \(AfterMeetingSettings.Key.agentThread)) in config.json"
        }
    }

    /// The summary provider for "Your prompt", resolved like `kleoth summarize`
    /// does (config.json's provider settings and keys), when the action runs.
    static func promptBackend() async throws -> AfterMeetingPromptBackend {
        let settings = Settings.load()
        switch await ProviderBootstrap.select(task: .summary, pick: nil, settings: settings, credentials: Credentials.resolve()) {
        case .success(let (factory, selection)):
            return AfterMeetingPromptBackend(client: try factory.client(for: selection.provider), model: selection.model,
                                             provider: selection.provider)
        case .failure(let error):
            throw error
        }
    }

    static func resolve(_ meeting: String, in library: LibraryOptions) throws -> MeetingListing {
        do {
            return try library.library.resolve(meeting, allowOutside: true)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }
}
