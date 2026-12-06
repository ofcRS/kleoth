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
                    guard let entry = item.record[action] else { continue }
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
            exits 75. Exit status: 0 all done, 75 one is worth running again later, 1 one failed.
            """
        )

        @Argument(help: "The meeting: folder name, unique prefix, or path.")
        var meeting: String

        @Option(name: .long, parsing: .upToNextOption, help: ArgumentHelp(
            "Which actions: notes, webhook, command (repeatable). Default: every one that is on.", valueName: "id"))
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
                    throw ValidationError("Unknown action “\(id)”: use notes, webhook or command.")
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

        /// The actions to run, in run order.
        func actions(settings: AfterMeetingSettings) -> [AfterMeetingAction] {
            let named = action.compactMap(AfterMeetingAction.init(rawValue:))
            let chosen = named.isEmpty ? settings.enabledActions.filter { $0 != .reminders } : named
            return AfterMeetingAction.runOrder.filter(chosen.contains)
        }

        func run() async throws {
            let listing = try ActionsCLI.resolve(meeting, in: library)
            let settings = settings(base: Settings.load().afterMeeting)
            let chosen = actions(settings: settings)
            guard !chosen.isEmpty else {
                throw ValidationError("No action is on in config.json: name one with --action (notes, webhook, command).")
            }
            let worst = try await perform(chosen, in: listing.directory, engine: AfterMeetingEngine(settings: settings))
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

enum ActionsCLI {
    static func resolve(_ meeting: String, in library: LibraryOptions) throws -> MeetingListing {
        do {
            return try library.library.resolve(meeting, allowOutside: true)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }
}
