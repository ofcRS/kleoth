import ArgumentParser
import Foundation
import KleothCore

/// `kleoth context`: personal context for summaries (design 2026-12-06).
/// Neither subcommand calls a model or sends anything anywhere.
struct ContextCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "context",
        abstract: "Personal context for summaries: preview what a summary would be sent, rebuild the people files.",
        subcommands: [Preview.self, People.self]
    )

    struct Preview: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the personal context a summary of this meeting would carry. Reads only; sends nothing."
        )

        @Argument(help: "A meeting folder. Defaults to the newest meeting with a transcript.")
        var meeting: String?

        @Option(name: .long, help: "The folder that holds the meetings and context/ (defaults to settings).")
        var out: String?

        func run() async throws {
            let settings = Settings.load()
            if !settings.personalContext {
                FileHandle.standardError.write(Data("Personal context is off (personal_context in ~/.config/kleoth/config.json): a summary sends none. The preview shows what it would send.\n".utf8))
            }
            let (title, block) = try preview(settings: settings)
            guard let block else {
                print("Nothing to send\(title.map { " for “\($0)”" } ?? ""): no profile text, no event notes, no people or earlier meetings Kleoth knows.")
                return
            }
            if let title { print("For “\(title)” (the quote code is a sample; each request draws its own):\n") }
            print(block.text)
            print("")
            print("\(block.text.count) characters of at most \(PersonalContextPrompt.totalLimit).")
            for source in block.sources {
                let label = [source.kind, source.name, source.relation, source.path].compactMap { $0 }.joined(separator: " · ")
                print("  \(source.status): \(label) (\(source.characters))")
            }
        }

        func preview(settings: Settings) throws -> (String?, PersonalContextBlock?) {
            guard let meeting else {
                let outputDir = out.map { URL(fileURLWithPath: $0) } ?? settings.outputDir
                let result = PersonalContext(outputDir: outputDir).preview()
                return (result.meetingTitle, result.block)
            }
            let dir = URL(fileURLWithPath: meeting)
            let outputDir = out.map { URL(fileURLWithPath: $0) } ?? dir.deletingLastPathComponent()
            let metadata = try MeetingStore(baseDir: outputDir).loadMetadata(in: dir)
            let context = PersonalContext(outputDir: outputDir)
            let inputs = context.inputs(meetingDir: dir, metadata: metadata,
                                        scan: ContextMeetingScan.scan(outputDir: outputDir))
            return (metadata.title, PersonalContextPrompt.block(inputs, code: PersonalContext.previewCode))
        }
    }

    struct People: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write context/people/<name>.md for everyone in your meetings' calendar events. No model call; your notes in those files are kept."
        )

        @Option(name: .long, help: "The folder that holds the meetings and context/ (defaults to settings).")
        var out: String?

        func run() async throws {
            let outputDir = out.map { URL(fileURLWithPath: $0) } ?? Settings.load().outputDir
            let context = PersonalContext(outputDir: outputDir)
            let written = context.people.rebuildAll(scan: ContextMeetingScan.scan(outputDir: outputDir))
            print("\(written.count) people file\(written.count == 1 ? "" : "s") written or updated in \(context.files.peopleDirectory.path)")
        }
    }
}
