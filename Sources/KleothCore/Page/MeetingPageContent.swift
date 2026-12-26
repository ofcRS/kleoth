import Foundation

/// What a meeting's page reads from its folder. Every file by itself: one that
/// can't be read never hides the others.
public struct MeetingPageContent: Sendable {
    public enum Part<Value: Sendable>: Sendable {
        /// `savedText`: what the Markdown file beside it still says.
        case missing, unreadable(savedText: String?), value(Value)

        public var value: Value? {
            if case .value(let value) = self { return value }
            return nil
        }
    }

    /// Nil: no `meta.json`, or one that can't be read.
    public var metadata: MeetingMetadata?
    public var summary: Part<MeetingSummary>
    public var speakerNames: [String: String]
    public var checks: [CheckedAnswer]
    /// Saved transcript versions (tiers), the shown one first.
    public var versions: [String]
    public var hasTranscriptFile: Bool
    /// Sound that a crash left unfinished: Transcribe finishes it.
    public var hasUnfinishedSound: Bool

    /// Small files only; `transcript(in:)` is the one that takes long.
    public init(from dir: URL) {
        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        metadata = try? store.loadMetadata(in: dir)
        do {
            summary = try store.loadSummary(in: dir).map { .value($0) } ?? .missing
        } catch {
            summary = .unreadable(savedText: Self.savedText("summary.md", in: dir))
        }
        speakerNames = store.loadSpeakerMap(in: dir)?.names ?? [:]
        checks = CheckedAnswer.all(in: LiveCheckRecordStore(meetingDir: dir).load())
        versions = store.availableVariantTiers(in: dir)
        hasTranscriptFile = files.contains("transcript.json")
        hasUnfinishedSound = files.contains { UnfinishedMeeting.laneFileName(forInFlight: $0) != nil }
    }

    /// Seconds for a long meeting: never on the main thread.
    public static func transcript(in dir: URL) -> Part<Transcript> {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path) else { return .missing }
        do {
            return .value(try MeetingStore(baseDir: dir.deletingLastPathComponent()).loadTranscript(in: dir))
        } catch {
            return .unreadable(savedText: savedText("transcript.md", in: dir))
        }
    }

    /// A Markdown file without what the page shows elsewhere: the title, the
    /// line with date and participants, the transcript. Nil when nothing is left.
    private static func savedText(_ name: String, in dir: URL) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else { return nil }
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
        lines = Array(lines.drop { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        if let line = lines.first, line.hasPrefix("*"), line.contains("* — Participants:") { lines.removeFirst() }
        if name == "summary.md", let transcript = lines.firstIndex(of: "## Transcript") { lines.removeSubrange(transcript...) }
        let saved = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? nil : saved
    }
}

/// An answer of Check that, for "Checked during the call".
public struct CheckedAnswer: Sendable, Equatable, Identifiable {
    public var id: Int
    /// The end of what was checked, on the meeting's clock.
    public var seconds: Double
    /// The line to say aloud, without "Say:".
    public var say: String?
    public var detail: String

    /// The presses that were answered, in order of time. `id` is the place in
    /// the file, which only grows.
    public static func all(in log: LiveCheckLog?) -> [CheckedAnswer] {
        let answers = (log?.checks ?? []).enumerated().compactMap { index, entry -> CheckedAnswer? in
            guard entry.kind == nil || entry.kind == LiveCheckEntry.Kind.press, entry.outcome == "answered",
                  let reply = entry.answer, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let answer = LiveCheckAnswer(reply: reply)
            return CheckedAnswer(id: index, seconds: entry.windowEnd, say: answer.say, detail: answer.detail)
        }
        return answers.sorted { ($0.seconds, $0.id) < ($1.seconds, $1.id) }
    }
}
