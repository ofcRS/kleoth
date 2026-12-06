import Foundation

/// Personal context for summaries (design 2026-12-06): reads the files under
/// `context/` and the meetings' `meta.json`, writes the people files, builds
/// the block (`PersonalContextPrompt`) and records what a summary was sent
/// (`context.json`). One type for the app, the CLI and Settings' preview, so
/// the preview is the request.
public struct PersonalContext: Sendable {
    public let files: PersonalContextFiles
    public var people: PeopleDirectory { PeopleDirectory(files: files) }

    public init(outputDir: URL) { files = PersonalContextFiles(outputDir: outputDir) }

    /// For a summary about to run: this meeting's people files rewritten,
    /// then the block (nil = nothing to send). `meetingDir` nil (an import
    /// whose folder doesn't exist yet): the profile and the event's notes only.
    public func prepare(meetingDir: URL?, metadata: MeetingMetadata, code: String = LiveCheckPrompt.makeCode()) -> PersonalContextBlock? {
        let scan = meetingDir == nil ? [] : ContextMeetingScan.scan(outputDir: files.outputDir)
        if let meetingDir {
            let current = ContextMeeting(folder: meetingDir, metadata: metadata, hasSummary: false)
            // The meeting's own entry with the metadata in hand (its meta.json may be older).
            let others = scan.filter { !$0.folder.isSameFolder(as: meetingDir) }
            people.update(people: current.people, scan: others + [current])
        }
        return PersonalContextPrompt.block(inputs(meetingDir: meetingDir, metadata: metadata, scan: scan), code: code)
    }

    /// What the block would hold for this meeting. Reads only.
    public func inputs(meetingDir: URL?, metadata: MeetingMetadata, scan: [ContextMeeting]) -> PersonalContextInputs {
        var inputs = PersonalContextInputs(
            profile: files.readProfile(),
            profilePath: files.relativePath(files.profileURL),
            eventNotes: metadata.context?.calendarNotes
        )
        guard let meetingDir else { return inputs }
        var current = ContextMeeting(folder: meetingDir, metadata: metadata, hasSummary: false)
        if current.startedAt == nil { current.startedAt = Date() }
        let before = EarlierMeetings.before(current, among: scan).filter { !$0.isLarge }
        // The one earlier meeting a person's line may name: the newest with
        // exactly this meeting's people (review round item 1).
        let lastTogether = before.first { EarlierMeetings.samePeople(current.people, $0.people) }

        if !current.isLarge {
            inputs.people = current.people.compactMap { person in
                guard let name = Self.blockName(person) else { return nil }
                let url = people.url(for: person)
                return PersonalContextPerson(
                    name: name, earlierMeetings: before.filter { $0.has(person) }.count,
                    lastMet: lastTogether?.day, lastTitle: lastTogether?.title,
                    notes: people.notes(for: person),
                    path: FileManager.default.fileExists(atPath: url.path) ? files.relativePath(url) : nil
                )
            }
        }

        let store = MeetingStore(baseDir: files.outputDir)
        inputs.earlierMeetings = EarlierMeetings.pick(for: current, among: scan).compactMap { pick in
            guard let summary = (try? store.loadSummary(in: pick.meeting.folder)) ?? nil else { return nil }
            return PersonalContextEarlierMeeting(
                title: pick.meeting.title, date: pick.meeting.day, relation: pick.relation,
                tldr: summary.tldr, actionItems: summary.actionItems, path: files.relativePath(pick.meeting.folder)
            )
        }
        return inputs
    }

    /// A person as the block names them: never an address. A name read from
    /// an address without a separator ("anna@…") is its local part.
    static func blockName(_ person: MeetingAttendee) -> String? {
        guard let name = person.displayName else { return nil }
        guard let at = name.firstIndex(of: "@") else { return name }
        let local = name[..<at].trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? nil : local
    }

    /// Settings' preview: the block for the newest meeting with a transcript
    /// (or the profile alone when there is none), with that meeting's title.
    /// Writes nothing; the code is a fixed sample so the text reads stably.
    public func preview() -> (meetingTitle: String?, block: PersonalContextBlock?) {
        let scan = ContextMeetingScan.scan(outputDir: files.outputDir)
        let store = MeetingStore(baseDir: files.outputDir)
        let newest = scan.first { FileManager.default.fileExists(atPath: $0.folder.appendingPathComponent("transcript.json").path) }
        guard let newest, let metadata = try? store.loadMetadata(in: newest.folder) else {
            let inputs = PersonalContextInputs(profile: files.readProfile(), profilePath: files.relativePath(files.profileURL))
            return (nil, PersonalContextPrompt.block(inputs, code: Self.previewCode))
        }
        let inputs = inputs(meetingDir: newest.folder, metadata: metadata, scan: scan)
        return (metadata.title, PersonalContextPrompt.block(inputs, code: Self.previewCode))
    }

    /// Stands in for the per-request code in the preview.
    public static let previewCode = "0123456789ab"

    // MARK: - context.json

    /// After a summary was written into `dir`: `context.json` for the block it
    /// was sent, or — sent none — no `context.json`, so the file never
    /// describes another summary. `leftOut` (a block built but not sent,
    /// `PersonalContextRecord.transcriptTooLong`): a record saying so, with no
    /// block text and every source `left_out`. Best effort: a failed write
    /// leaves the summary.
    public static func recordSummary(_ block: PersonalContextBlock?, leftOut: String? = nil, metadata: MeetingMetadata,
                                     in dir: URL, now: Date = Date()) {
        let url = dir.appendingPathComponent(PersonalContextFiles.recordFileName)
        guard let block else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let sent = leftOut == nil
        let record = PersonalContextRecord(
            writtenAt: formatter.string(from: now), summaryProvider: metadata.summaryProvider, model: metadata.model,
            characters: sent ? block.text.count : 0, block: sent ? block.text : "",
            sources: sent ? block.sources : block.sources.map { source in
                var source = source
                source.characters = 0
                source.status = "left_out"
                return source
            },
            leftOut: leftOut
        )
        guard let data = try? MeetingStore.makeEncoder().encode(record) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// `context.json`: what a meeting's summary was sent (design §2.2).
public struct PersonalContextRecord: Codable, Sendable, Equatable {
    public var writtenAt: String
    public var summaryProvider: String?
    public var model: String?
    public var characters: Int
    /// The exact text sent ("" when `leftOut`).
    public var block: String
    public var sources: [PersonalContextSource]
    /// Why the block was built but not sent; nil when it was sent.
    public var leftOut: String?

    /// `left_out`: the transcript and the block together were over the
    /// summarizer's token guard, so the summary went without the block
    /// (review round item 9) rather than failing as too long.
    public static let transcriptTooLong = "transcript_too_long"

    public init(writtenAt: String, summaryProvider: String?, model: String?, characters: Int, block: String,
                sources: [PersonalContextSource], leftOut: String? = nil) {
        self.writtenAt = writtenAt; self.summaryProvider = summaryProvider; self.model = model
        self.characters = characters; self.block = block; self.sources = sources; self.leftOut = leftOut
    }

    public static func load(in dir: URL) -> PersonalContextRecord? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(PersonalContextFiles.recordFileName)) else { return nil }
        return try? MeetingStore.makeDecoder().decode(PersonalContextRecord.self, from: data)
    }
}
