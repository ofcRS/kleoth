import Foundation

/// Persists meeting artifacts (raw response, transcript, summary, markdown,
/// speaker map, metadata) to a per-meeting directory under `baseDir`.
public struct MeetingStore {
    public let baseDir: URL
    /// Called before each change to a file, for the tests: a copy of the folder
    /// then is what a crash there leaves.
    let beforeWrite: @Sendable () -> Void

    public init(baseDir: URL) {
        self.init(baseDir: baseDir, beforeWrite: {})
    }

    init(baseDir: URL, beforeWrite: @escaping @Sendable () -> Void) {
        self.baseDir = baseDir
        self.beforeWrite = beforeWrite
    }

    /// Saves all artifacts for a meeting into an explicit directory and returns
    /// it. The directory is created if needed; existing artifacts in it are
    /// overwritten (used both for fresh saves and for in-place re-saves such as
    /// speaker renaming).
    ///
    /// Layout (inside `dir`):
    /// - `transcript.json` — raw `ScribeResponse` (only when non-nil)
    /// - `summary.json`    — `MeetingSummary` (only when non-nil)
    /// - `speakers.json`   — `SpeakerMap` (only when non-nil)
    /// - `meta.json`       — `MeetingMetadata` (always)
    /// - `transcript.md`   — the normalized transcript as "Name: text" lines
    /// - `summary.md`      — `summaryMarkdown` (only when non-nil)
    ///
    /// For live recordings `dir` is the same folder the audio (`mic.m4a` /
    /// `system.m4a` / `meeting.m4a`) was captured into, so one meeting is one
    /// self-contained folder. Use ``uniqueMeetingDirectory(in:date:)`` to derive
    /// a fresh, collision-free `dir` when there is no pre-existing folder.
    ///
    /// JSON is encoded pretty-printed, with sorted keys and snake_case keys so
    /// it round-trips with the read side and the rest of the toolchain.
    ///
    /// A new transcript removes the failure in `status.json`, a new summary a
    /// summary failure. `summaryIsNew: false` = the same summary with other
    /// names in it: a summary failure stays. A new transcript without its
    /// summary marks one left in the folder (`outdated_summary`).
    ///
    /// A new transcript never replaces one that isn't put away first: that one,
    /// with its summary, is copied to `variants/<its tier>/`, whatever the
    /// caller thought was in the folder. Of another tier, it leaves the folder
    /// with its summary; of the same tier, the summary stays, marked. If the copy
    /// fails, the folder stays as it was and the new transcript is kept beside
    /// (`MeetingStoreError.transcriptUnsaved`).
    @discardableResult
    public func save(
        in dir: URL,
        raw: ScribeResponse?,
        transcript: Transcript,
        summary: MeetingSummary?,
        summaryMarkdown: String?,
        speakerMap: SpeakerMap?,
        metadata: MeetingMetadata,
        summaryIsNew: Bool = true
    ) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Before the lock: a long transcript takes longer to encode than to save.
        let raw = try raw.map { try Self.makeEncoder().encode($0) }
        return try locked(dir) {
            try write(in: dir, raw: raw, transcript: transcript, summary: summary, summaryMarkdown: summaryMarkdown,
                      speakerMap: speakerMap, metadata: metadata, summaryIsNew: summaryIsNew)
        }
    }

    static let lockName = ".save.lock"

    /// One writer per meeting folder, `kleoth` beside the app included. Taken
    /// before `.status.lock`, never the other way round, and never twice.
    private func locked<Value>(_ dir: URL, _ change: () throws -> Value) rethrows -> Value {
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.lockName), wait: true)
        defer { lock?.release() }
        return try change()
    }

    /// `save` for a caller that holds the lock.
    @discardableResult
    private func write(
        in dir: URL,
        raw: Data?,
        transcript: Transcript,
        summary: MeetingSummary?,
        summaryMarkdown: String?,
        speakerMap: SpeakerMap?,
        metadata: MeetingMetadata,
        summaryIsNew: Bool = true
    ) throws -> URL {
        let encoder = Self.makeEncoder()
        let status = MeetingStatusStore()
        let before = status.load(in: dir)
        func hasOldSummary() -> Bool {
            raw != nil && summary == nil && FileManager.default.fileExists(atPath: dir.appendingPathComponent("summary.json").path)
        }
        var outdatesSummary = hasOldSummary()
        let metaData = try encoder.encode(metadata)

        // transcript.json holds the raw Scribe response (only when present).
        if let raw {
            let tier = metadata.transcriptTier ?? TranscriptTier.local
            // First, so that nothing that fails below loses it: it may be paid.
            let unsaved = dir.appendingPathComponent(Self.unsavedTranscriptName(tier))
            try put(raw, at: unsaved)
            do {
                // Again: the engine may have run for minutes.
                try checkNothingLocked(in: dir)
                // No stop between two writes leaves a transcript under another
                // engine's name. For a moment there is none; the page offers the
                // one put away.
                if let earlier = try keepTranscriptAsVariant(in: dir), earlier != tier {
                    try removeActiveVariant(in: dir)
                    outdatesSummary = hasOldSummary()
                }
                try put(metaData, at: dir.appendingPathComponent("meta.json"))
                // Marked first: who reads the new transcript finds the mark.
                if outdatesSummary { try? status.setOutdatedSummary(true, in: dir) }
                try move(unsaved, over: dir.appendingPathComponent("transcript.json"))
            } catch {
                try? status.setOutdatedSummary(before.outdatedSummary, in: dir)
                throw MeetingStoreError.transcriptUnsaved(file: unsaved.lastPathComponent, reason: MeetingProblem.reason(for: error))
            }
        }

        if let summary {
            try put(encoder.encode(summary), at: dir.appendingPathComponent("summary.json"))
        }

        if let speakerMap {
            try put(encoder.encode(speakerMap), at: dir.appendingPathComponent("speakers.json"))
        }

        // meta.json is always written.
        if raw == nil { try put(metaData, at: dir.appendingPathComponent("meta.json")) }

        // transcript.md is the human-readable rendering of the utterances.
        try put(Data(Self.renderTranscriptLines(transcript).utf8), at: dir.appendingPathComponent("transcript.md"))

        if let summaryMarkdown {
            try put(Data(summaryMarkdown.utf8), at: dir.appendingPathComponent("summary.md"))
        }

        // Best-effort: a problem with status.json never fails a save.
        if raw != nil {
            try? status.clearFailure(in: dir)
        } else if summary != nil {
            if summaryIsNew {
                try? status.clearFailure([.summary], in: dir)
            } else if let failure = before.failure, failure.step == .summary {
                try? status.keepFailure(failure, in: dir)
            }
        }
        if raw != nil ? !outdatesSummary : (summary != nil && summaryIsNew) {
            try? status.setOutdatedSummary(false, in: dir)
        }

        return dir
    }

    // MARK: - Single writes

    private func put(_ data: Data, at url: URL) throws {
        beforeWrite()
        try data.write(to: url, options: .atomic)
    }

    private func remove(_ url: URL) throws {
        beforeWrite()
        try FileManager.default.removeItem(at: url)
    }

    /// In one step, in place of a file that is there.
    private func move(_ source: URL, over target: URL) throws {
        beforeWrite()
        guard rename(source.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Whole or not at all, with its date: `status.json` compares by it.
    private func copy(_ source: URL, over target: URL) throws {
        let part = source.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).new")
        try? FileManager.default.removeItem(at: part)
        beforeWrite()
        try FileManager.default.copyItem(at: source, to: part)
        try move(part, over: target)
    }

    /// Where a new transcript stays when it can't be put in its place.
    static func unsavedTranscriptName(_ tier: String) -> String { "transcript.\(tier).unsaved.json" }

    /// Saves a summary a model has just written, and its Markdown. The title
    /// and speaker names on disk now stay: `kleoth rename` or another Mac may
    /// have given them while the model wrote, and it knew only `names`, the map
    /// already in `transcript`. `metadata` names the model and the cost.
    @discardableResult
    public func saveSummary(
        _ summary: MeetingSummary,
        transcript: Transcript,
        askedWith names: SpeakerMap?,
        metadata: MeetingMetadata,
        includeTranscript: Bool = true,
        in dir: URL
    ) throws -> (summary: MeetingSummary, transcript: Transcript, metadata: MeetingMetadata) {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try locked(dir) {
            var (summary, transcript, metadata) = (summary, transcript, metadata)
            if let title = try? loadMetadata(in: dir).title { metadata.title = title }
            if let now = loadSpeakerMap(in: dir), now.names != names?.names {
                summary = SpeakerMapper.apply(now, toSummary: summary, previousTranscript: transcript)
                transcript = SpeakerMapper.apply(now, to: transcript)
            }
            // Adopt the model's title only when the current one is an auto-generated
            // placeholder — a calendar- or user-supplied title is always kept — and
            // only a real one, never placeholder text (`MeetingNaming.titleToAdopt`).
            // Before rendering: the Markdown's heading is the title.
            if let title = MeetingNaming.titleToAdopt(generated: summary.title, replacing: metadata.title) {
                metadata.title = title
            }
            let markdown = MarkdownRenderer.render(
                summary: summary, transcript: transcript, metadata: metadata, includeTranscript: includeTranscript)
            try write(in: dir, raw: nil, transcript: transcript, summary: summary, summaryMarkdown: markdown,
                      speakerMap: nil, metadata: metadata)
            return (summary, transcript, metadata)
        }
    }

    /// Loads the normalized transcript stored in `dir`, with speaker names
    /// applied from `speakers.json` when present.
    ///
    /// `transcript.json` is the raw `ScribeResponse`, so it is normalized back
    /// into a `Transcript` (yielding bare `speaker_0` / `speaker_1` ids). This
    /// is the single chokepoint every reader goes through, so applying any saved
    /// `SpeakerMap` here is what keeps "You"/"Them" (and renamed) labels intact
    /// on re-summarize and redisplay — not just on first processing.
    public func loadTranscript(in dir: URL) throws -> Transcript {
        let rawURL = dir.appendingPathComponent("transcript.json")
        let data = try Data(contentsOf: rawURL)
        // The tier decides how channels are split into turns (on-device vs Scribe).
        // A nil tier (no readable meta.json, or none recorded) deliberately means
        // "not local" here: the turn rule stays off, since a meeting from before
        // tiers were recorded may be Scribe. The variant helpers below default nil
        // to local instead, but only to name an archive folder.
        let tier = (try? loadMetadata(in: dir))?.transcriptTier
        return try Self.decodeTranscript(data, tier: tier, speakerMap: loadSpeakerMap(in: dir))
    }

    /// `transcript.json`'s bytes as a `Transcript`, normalized for `tier` and
    /// with `speakerMap`'s names applied: `loadTranscript` without the file
    /// reads (the meetings library reads its files itself, never through a link).
    public static func decodeTranscript(_ data: Data, tier: String?, speakerMap: SpeakerMap?) throws -> Transcript {
        let raw = try makeDecoder().decode(ScribeResponse.self, from: data)
        let transcript = TranscriptNormalizer.normalize(raw, tier: tier)
        if let speakerMap {
            return SpeakerMapper.apply(speakerMap, to: transcript)
        }
        return transcript
    }

    /// Loads the `SpeakerMap` stored in `dir/speakers.json`, if any.
    public func loadSpeakerMap(in dir: URL) -> SpeakerMap? {
        let url = dir.appendingPathComponent("speakers.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self.decodeSpeakerMap(data)
    }

    public static func decodeSpeakerMap(_ data: Data) -> SpeakerMap? {
        try? makeDecoder().decode(SpeakerMap.self, from: data)
    }

    /// Loads the summary stored in `dir`, if any.
    public func loadSummary(in dir: URL) throws -> MeetingSummary? {
        let url = dir.appendingPathComponent("summary.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try Self.decodeSummary(data)
    }

    public static func decodeSummary(_ data: Data) throws -> MeetingSummary {
        try makeDecoder().decode(MeetingSummary.self, from: data)
    }

    /// Loads the metadata stored in `dir/meta.json`.
    public func loadMetadata(in dir: URL) throws -> MeetingMetadata {
        let data = try Data(contentsOf: dir.appendingPathComponent("meta.json"))
        return try Self.makeDecoder().decode(MeetingMetadata.self, from: data)
    }

    /// Whether the meeting's folder is gone, in the Trash say. Not when the folder it lies in is missing too: that one can
    /// be on a disk that isn't there now.
    public static func isGone(_ dir: URL) -> Bool {
        !FileManager.default.fileExists(atPath: dir.path)
            && FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().path)
    }

    /// Compares and writes under one lock. `keepTheOther`: the meeting has another title by now, and it stays.
    @discardableResult
    public func renameMeeting(in dir: URL, to title: TypedTitle) throws -> TypedTitle.Verdict {
        try locked(dir) {
            let verdict = title.verdict(file: try loadMetadata(in: dir).title, summary: ((try? loadSummary(in: dir)) ?? nil)?.title)
            if verdict == .write { try retitle(dir, to: title.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return verdict
        }
    }

    /// Renames a meeting in place: rewrites `meta.json` with the new title and,
    /// when the meeting has a transcript, re-renders the Markdown artifacts
    /// (whose headers carry the title) so the user-owned files match. Every
    /// other artifact — raw transcript, summary JSON, speaker map, status — is untouched.
    /// The title is the caller's responsibility to validate (trim / non-empty).
    @discardableResult
    public func renameMeeting(in dir: URL, to title: String) throws -> MeetingMetadata {
        try locked(dir) { try retitle(dir, to: title) }
    }

    /// For a caller that holds the lock.
    @discardableResult
    private func retitle(_ dir: URL, to title: String) throws -> MeetingMetadata {
        var metadata = try loadMetadata(in: dir)
        metadata.title = title

        if let transcript = try? loadTranscript(in: dir) {
            let summary = (try? loadSummary(in: dir)) ?? nil
            let markdown = MarkdownRenderer.render(
                summary: summary,
                transcript: transcript,
                metadata: metadata,
                includeTranscript: true
            )
            try write(
                in: dir,
                raw: nil,
                transcript: transcript,
                summary: nil,
                // Mirror the pipeline guard: never write a summary.md for a
                // transcript-only meeting (summarization failed / no key), or
                // other readers would treat the empty file as a real summary.
                summaryMarkdown: summary == nil ? nil : markdown,
                speakerMap: nil,
                metadata: metadata
            )
        } else {
            // No transcript yet (e.g. processing failed): persist just the title.
            let data = try Self.makeEncoder().encode(metadata)
            try put(data, at: dir.appendingPathComponent("meta.json"))
        }
        return metadata
    }

    // MARK: - Transcript variants

    /// The root artifacts that belong to one transcript variant. Everything else
    /// in a meeting folder — audio, `speakers.json`, `meta.json` — is shared
    /// across tiers and never moves.
    /// `context.json` (personal context, design 2026-12-06) describes its
    /// summary, so it moves, comes back and is removed with it.
    private static let variantArtifacts = [
        "transcript.json", "transcript.md", "summary.json", "summary.md", PersonalContextFiles.recordFileName,
    ]

    private func variantsDir(in dir: URL) -> URL {
        dir.appendingPathComponent("variants", isDirectory: true)
    }

    private func variantDir(for tier: String, in dir: URL) -> URL {
        variantsDir(in: dir).appendingPathComponent(tier, isDirectory: true)
    }

    /// Puts the active (root) transcript set away into `variants/<tier>/`, where
    /// `<tier>` is the tier recorded in `meta.json` (`nil` → local). A no-op when
    /// there is no root `transcript.json`. Re-archiving a tier replaces its
    /// previous archive, so there is at most one copy per tier. The files leave
    /// the root — which also removes today's stale-summary hazard (`save` never
    /// deletes an old `summary.json` when a rerun's summary fails) — but only
    /// once the copy is whole.
    public func archiveActiveVariant(in dir: URL) throws {
        try locked(dir) { try putActiveVariantAway(in: dir) }
    }

    private func putActiveVariantAway(in dir: URL) throws {
        guard try keepTranscriptAsVariant(in: dir) != nil else { return }
        try removeActiveVariant(in: dir)
        try? MeetingStatusStore().clearFailure([.summary], in: dir)
    }

    /// `transcript.json` first: a summary without it is nobody's.
    private func removeActiveVariant(in dir: URL) throws {
        for url in Self.variantArtifacts.map(dir.appendingPathComponent) where FileManager.default.fileExists(atPath: url.path) {
            try remove(url)
        }
    }

    private func activeVariantInfo(in dir: URL) -> TranscriptVariantInfo {
        let metadata = try? loadMetadata(in: dir)
        let status = MeetingStatusStore().load(in: dir)
        return TranscriptVariantInfo(
            transcriptTier: metadata?.transcriptTier ?? TranscriptTier.local,
            model: metadata?.model,
            // None in `meta.json` is OpenRouter's; none in `variant.json` is not known.
            summaryProvider: metadata?.summaryProvider ?? (metadata?.model == nil ? nil : AIProvider.openRouter.rawValue),
            languageCode: metadata?.languageCode,
            cost: metadata?.cost,
            outdatedSummary: status.outdatedSummary ? true : nil,
            summaryFailure: status.failure?.step == .summary ? status.failure : nil
        )
    }

    /// Copies the active transcript set to `variants/<tier>/` and returns the
    /// tier; nil without a transcript. A copy, so one that fails changes nothing.
    /// It replaces the tier's earlier copy, only once it is whole.
    private func keepTranscriptAsVariant(in dir: URL) throws -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path) else { return nil }
        let info = activeVariantInfo(in: dir)
        let tier = info.transcriptTier ?? TranscriptTier.local
        let target = variantDir(for: tier, in: dir)
        // Hidden: `availableVariantTiers` never takes half a copy for a version.
        let copy = variantsDir(in: dir).appendingPathComponent(".\(tier).new", isDirectory: true)
        if fm.fileExists(atPath: copy.path) { try fm.removeItem(at: copy) }
        do {
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            beforeWrite()
            try info.write(to: copy.appendingPathComponent("variant.json"))
            for name in Self.variantArtifacts where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
                beforeWrite()
                try fm.copyItem(at: dir.appendingPathComponent(name), to: copy.appendingPathComponent(name))
            }
            if fm.fileExists(atPath: target.path) { beforeWrite(); try fm.removeItem(at: target) }
            beforeWrite()
            try fm.moveItem(at: copy, to: target)
        } catch {
            try? fm.removeItem(at: copy)
            throw error
        }
        return tier
    }

    /// Before a run that costs time or money, the first one too: throws when the
    /// folder can't take a new transcript, or the one in it could not be put away.
    public func checkTranscriptCanBeReplaced(in dir: URL) throws {
        let fm = FileManager.default
        func checkFolder(_ folder: URL) throws {
            let isFolder = (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            guard isFolder, fm.isWritableFile(atPath: folder.path) else {
                throw MeetingStoreError.transcriptNotPutAway(folder: folder.lastPathComponent)
            }
        }
        // `save` makes a folder that isn't there: what it would be made in counts.
        var place = dir.standardizedFileURL
        while !fm.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        try checkNothingLocked(in: place)
        try checkFolder(place)
        guard fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path) else { return }
        let tier = activeVariantInfo(in: dir).transcriptTier ?? TranscriptTier.local
        for name in Self.variantArtifacts + ["meta.json"] {
            let file = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { continue }
            guard let handle = try? FileHandle(forReadingFrom: file) else { throw MeetingStoreError.transcriptFileUnreadable(name) }
            try? handle.close()
        }
        for folder in [variantsDir(in: dir), variantDir(for: tier, in: dir)] where fm.fileExists(atPath: folder.path) {
            try checkFolder(folder)
        }
    }

    /// A file locked in Finder can be read but neither replaced nor removed, and
    /// a copy of it is locked too: a save or a restore would stop half-way.
    private func checkNothingLocked(in dir: URL) throws {
        // Not `resourceValues`: a URL keeps the values it has read.
        func isLocked(_ url: URL) -> Bool {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.immutable] as? Bool == true
        }
        if isLocked(dir) { throw MeetingStoreError.locked(dir.lastPathComponent) }
        let versions = FileManager.default.enumerator(atPath: variantsDir(in: dir).path)?.compactMap { $0 as? String } ?? []
        let names = Self.variantArtifacts + ["meta.json", "speakers.json", MeetingStatusStore.fileName]
            + [TranscriptTier.local, TranscriptTier.sotaScribe].map(Self.unsavedTranscriptName)
            + ["variants"] + versions.map { "variants/" + $0 }
        if let name = names.first(where: { isLocked(dir.appendingPathComponent($0)) }) { throw MeetingStoreError.locked(name) }
    }

    /// Every transcript tier available for this meeting: the active (root) one
    /// plus each archived `variants/<tier>/` holding a `transcript.json`. The
    /// filesystem is the source of truth — no meta.json key tracks variants.
    /// The active tier (when any) comes first.
    public func availableVariantTiers(in dir: URL) -> [String] {
        let fm = FileManager.default
        var tiers: [String] = []
        if fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path) {
            tiers.append((try? loadMetadata(in: dir))?.transcriptTier ?? TranscriptTier.local)
        }
        if let subdirs = try? fm.contentsOfDirectory(
            at: variantsDir(in: dir),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for subdir in subdirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let tier = subdir.lastPathComponent
                guard !tiers.contains(tier),
                      fm.fileExists(atPath: subdir.appendingPathComponent("transcript.json").path)
                else { continue }
                tiers.append(tier)
            }
        }
        return tiers
    }

    /// Promotes an archived transcript variant to be the active (root) set,
    /// archiving the current root set under its own tier first. The root
    /// Markdown is re-rendered from the promoted JSON + the *current* meta title
    /// + `speakers.json` (never trusted from the archive, whose `.md` may carry
    /// a title from before a rename), and the transcript-derived meta fields
    /// (tier/model/language/cost) are swapped in from the variant's sidecar.
    /// Activating the already-active tier is a no-op. Everything that can
    /// ordinarily fail (decoding meta and the variant's transcript) is
    /// pre-validated BEFORE any file moves, so a corrupt variant can never
    /// strand the root mid-swap. A crash or a full disk leaves a folder where the
    /// same switch works again: archive → summary → meta + Markdown →
    /// transcript, and the archived copy goes last.
    public func activateVariant(_ tier: String, in dir: URL) throws {
        try locked(dir) { try promoteVariant(tier, in: dir) }
    }

    private func promoteVariant(_ tier: String, in dir: URL) throws {
        let fm = FileManager.default
        let source = variantDir(for: tier, in: dir)
        let hasActive = fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path)
        if hasActive,
           ((try? loadMetadata(in: dir))?.transcriptTier ?? TranscriptTier.local) == tier {
            return
        }
        guard fm.fileExists(atPath: source.appendingPathComponent("transcript.json").path) else {
            throw MeetingStoreError.variantNotFound(tier: tier)
        }
        guard fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path) else {
            throw MeetingStoreError.metadataMissing
        }

        try checkNothingLocked(in: dir)

        // 1. Pre-validate: decode the current meta, the variant's transcript,
        //    and its sidecar up front, before anything on disk is touched.
        var metadata = try loadMetadata(in: dir)
        let rawData = try Data(contentsOf: source.appendingPathComponent("transcript.json"))
        let raw = try Self.makeDecoder().decode(ScribeResponse.self, from: rawData)
        let info: TranscriptVariantInfo
        if let decoded = try? TranscriptVariantInfo(contentsOf: source.appendingPathComponent("variant.json")) {
            info = decoded
        } else {
            info = TranscriptVariantInfo(transcriptTier: tier)
        }
        let variantHasSummary = fm.fileExists(atPath: source.appendingPathComponent("summary.json").path)

        // 2. Archive the current root set under its own tier (no-op when the
        //    root is already empty, e.g. recovering from a crashed switch).
        try putActiveVariantAway(in: dir)

        // Before the files: who reads the pair finds the mark.
        try? MeetingStatusStore().setOutdatedSummary(variantHasSummary && info.outdatedSummary == true, in: dir)
        try? MeetingStatusStore().replaceSummaryFailure(info.summaryFailure, in: dir)

        // 3. Copy the variant's summary to root. Its `.md` files are left behind
        //    (and removed with the dir below): they are rendered in step 4. What a
        //    switch cut short left here belongs to no transcript (the archive took
        //    the active one's): it never describes the promoted transcript.
        try removeActiveVariant(in: dir)
        for name in ["summary.json", PersonalContextFiles.recordFileName] {
            let promoted = source.appendingPathComponent(name)
            guard fm.fileExists(atPath: promoted.path) else { continue }
            try copy(promoted, over: dir.appendingPathComponent(name))
        }

        // 4. Swap the transcript-derived meta fields from the variant's sidecar
        //    and re-render the root Markdown; one `write` writes transcript.md,
        //    summary.md (only when a summary exists), and meta.json atomically.
        //    The transcript comes after the engine's name, as in `write`.
        metadata.transcriptTier = info.transcriptTier ?? tier
        metadata.model = info.model
        // Not known in one put away by 0.10.0 and older: no AI is named.
        metadata.summaryProvider = info.summaryProvider ?? (info.model == nil ? nil : TranscriptVariantInfo.unknownProvider)
        metadata.languageCode = info.languageCode
        metadata.cost = info.cost

        var transcript = TranscriptNormalizer.normalize(raw, tier: metadata.transcriptTier)
        if let map = loadSpeakerMap(in: dir) {
            transcript = SpeakerMapper.apply(map, to: transcript)
        }
        let summary = (try? loadSummary(in: dir)) ?? nil
        let markdown = MarkdownRenderer.render(
            summary: summary,
            transcript: transcript,
            metadata: metadata,
            includeTranscript: true
        )
        try write(
            in: dir,
            raw: nil,
            transcript: transcript,
            summary: nil, // promoted above, byte for byte
            summaryMarkdown: summary == nil ? nil : markdown,
            speakerMap: nil,
            metadata: metadata
        )

        try copy(source.appendingPathComponent("transcript.json"), over: dir.appendingPathComponent("transcript.json"))

        // 5. Drop the promoted variant dir (and `variants/` itself when empty).
        beforeWrite()
        try? fm.removeItem(at: source)
        if let remaining = try? fm.contentsOfDirectory(atPath: variantsDir(in: dir).path),
           remaining.isEmpty {
            beforeWrite()
            try? fm.removeItem(at: variantsDir(in: dir))
        }
    }

    /// Reverts a meeting to "Untranscribed": removes the four root transcript
    /// artifacts, the entire `variants/` archive, the transcript from before a
    /// relabel, one that could not be put in its place and what `status.json` says of them, keeping the audio files and
    /// `speakers.json` (so a rename like You→Anna survives re-transcription —
    /// the pipeline re-applies the map and `writeDefaultSpeakerMapIfNeeded`
    /// never clobbers an existing one). `meta.json` is KEPT, with its
    /// transcript-derived fields (tier/model/summary provider/language/cost)
    /// stripped while the identity fields (title/date/startedAt/participants/
    /// consent) survive, so the title outlives a re-transcription. Removals go
    /// to the Trash by default (recoverable, matching row deletes); pass
    /// `trash: false` to delete outright. Idempotent — a second call is a clean
    /// no-op.
    public func removeTranscription(in dir: URL, trash: Bool = true) throws {
        try locked(dir) { try removeAll(in: dir, trash: trash) }
    }

    private func removeAll(in dir: URL, trash: Bool) throws {
        let fm = FileManager.default
        var doomed = Self.variantArtifacts.map { dir.appendingPathComponent($0) }
        doomed.append(variantsDir(in: dir))
        doomed.append(dir.appendingPathComponent(Self.relabelBackupName))
        doomed += [TranscriptTier.local, TranscriptTier.sotaScribe].map { dir.appendingPathComponent(Self.unsavedTranscriptName($0)) }
        for url in doomed where fm.fileExists(atPath: url.path) {
            if trash {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } else {
                try fm.removeItem(at: url)
            }
        }
        try? MeetingStatusStore().clearFailure(in: dir)
        try? MeetingStatusStore().setOutdatedSummary(false, in: dir)

        let metaURL = dir.appendingPathComponent("meta.json")
        guard fm.fileExists(atPath: metaURL.path) else { return }
        var metadata = try loadMetadata(in: dir)
        metadata.transcriptTier = nil
        metadata.model = nil
        metadata.summaryProvider = nil
        metadata.languageCode = nil
        metadata.cost = nil
        let data = try Self.makeEncoder().encode(metadata)
        try data.write(to: metaURL, options: .atomic)
    }

    // MARK: - Re-attributed transcripts

    /// Where ``replaceRawTranscript(in:with:)`` keeps the transcript it replaced.
    public static let relabelBackupName = "transcript.before-relabel.json"

    /// The transcript a re-attribution starts from: the backup of the first
    /// replaced one when it holds the same words as `transcript.json` (so a
    /// second run gives the same result), else `transcript.json` itself.
    /// Throws when a backup exists for other words (the meeting was transcribed
    /// again since): it is the user's file, never overwritten. `current` is
    /// `transcript.json` as it stands.
    public func relabelSource(in dir: URL) throws -> (raw: ScribeResponse, current: ScribeResponse, fromBackup: Bool) {
        let decoder = Self.makeDecoder()
        let current = try decoder.decode(
            ScribeResponse.self, from: Data(contentsOf: dir.appendingPathComponent("transcript.json")))
        let backupURL = dir.appendingPathComponent(Self.relabelBackupName)
        guard FileManager.default.fileExists(atPath: backupURL.path) else { return (current, current, false) }
        let backup = try decoder.decode(ScribeResponse.self, from: Data(contentsOf: backupURL))
        guard TranscriptRelabel.sameWords(backup, current) else {
            throw MeetingStoreError.staleRelabelBackup
        }
        return (backup, current, true)
    }

    /// `raw` as `transcript.json` stores it.
    public static func encodeRawTranscript(_ raw: ScribeResponse) throws -> Data {
        try makeEncoder().encode(raw)
    }

    /// `transcript` as `transcript.md` stores it.
    public static func transcriptLines(_ transcript: Transcript) -> String {
        renderTranscriptLines(transcript)
    }

    /// Replaces `transcript.json` with `raw` (the same words, new labels) and
    /// re-renders `transcript.md` and, when the meeting has a summary,
    /// `summary.md` (it embeds the transcript). The first file replaced is kept
    /// as ``relabelBackupName`` and never overwritten; each write is atomic;
    /// `meta.json`, `summary.json` and `speakers.json` are only read; the folder
    /// keeps its modification date (History orders a meeting with no start
    /// time by it). The summary's own text is NOT redone, and a failure in
    /// `status.json` stays.
    public func replaceRawTranscript(in dir: URL, with raw: ScribeResponse) throws {
        let folderModified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        defer {
            if let folderModified {
                try? FileManager.default.setAttributes([.modificationDate: folderModified], ofItemAtPath: dir.path)
            }
        }
        try locked(dir) { try relabel(in: dir, with: raw) }
    }

    private func relabel(in dir: URL, with raw: ScribeResponse) throws {
        let fm = FileManager.default
        let transcriptURL = dir.appendingPathComponent("transcript.json")
        let backupURL = dir.appendingPathComponent(Self.relabelBackupName)
        if !fm.fileExists(atPath: backupURL.path) {
            try Data(contentsOf: transcriptURL).write(to: backupURL, options: .atomic)
        }
        let status = MeetingStatusStore()
        let failure = status.load(in: dir).failure
        try Self.makeEncoder().encode(raw).write(to: transcriptURL, options: .atomic)
        if let failure, failure.step != .summary { try? status.keepFailure(failure, in: dir) }

        let transcript = try loadTranscript(in: dir)
        try Data(Self.renderTranscriptLines(transcript).utf8)
            .write(to: dir.appendingPathComponent("transcript.md"), options: .atomic)
        if let summary = try loadSummary(in: dir) {
            let markdown = MarkdownRenderer.render(
                summary: summary, transcript: transcript, metadata: try loadMetadata(in: dir), includeTranscript: true)
            try Data(markdown.utf8).write(to: dir.appendingPathComponent("summary.md"), options: .atomic)
        }
    }

    // MARK: - Stored audio durations

    /// The files whose stored `cost` carries the length the combine up to 0.5.7
    /// gave `meeting.m4a` (``MeetingAudioLanes/corrected(_:)``): `meta.json`
    /// and any archived `variants/<tier>/variant.json`. Read-only.
    public func storedAudioDurationsNeedingCorrection(in dir: URL, lanes: MeetingAudioLanes) -> [URL] {
        costFiles(in: dir).filter { url in
            guard let cost = Self.storedCost(at: url) else { return false }
            return lanes.corrected(cost) != nil
        }
    }

    /// Rewrites the stored `cost` of every file
    /// ``storedAudioDurationsNeedingCorrection(in:lanes:)`` names with the
    /// meeting's real duration (and the transcription cost scaled with it);
    /// nothing else in them changes, and the folder keeps its modification
    /// date (History orders a meeting with no start time by it; a background
    /// correction must not move the row). Returns the files rewritten.
    /// Idempotent: a corrected value no longer matches the old combine's length.
    @discardableResult
    public func correctStoredAudioDurations(in dir: URL, lanes: MeetingAudioLanes) throws -> [URL] {
        guard !storedAudioDurationsNeedingCorrection(in: dir, lanes: lanes).isEmpty else { return [] }
        let folderModified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        defer {
            if let folderModified {
                try? FileManager.default.setAttributes([.modificationDate: folderModified], ofItemAtPath: dir.path)
            }
        }
        return try locked(dir) { try correctCosts(in: dir, lanes: lanes) }
    }

    private func correctCosts(in dir: URL, lanes: MeetingAudioLanes) throws -> [URL] {
        var rewritten: [URL] = []
        for url in costFiles(in: dir) {
            if url.lastPathComponent == "meta.json" {
                var metadata = try Self.makeDecoder().decode(MeetingMetadata.self, from: Data(contentsOf: url))
                guard let cost = metadata.cost, let fixed = lanes.corrected(cost) else { continue }
                metadata.cost = fixed
                try Self.makeEncoder().encode(metadata).write(to: url, options: .atomic)
            } else {
                var info = try TranscriptVariantInfo(contentsOf: url)
                guard let cost = info.cost, let fixed = lanes.corrected(cost) else { continue }
                info.cost = fixed
                try info.write(to: url)
            }
            rewritten.append(url)
        }
        return rewritten
    }

    /// `meta.json` and every `variants/*/variant.json` present in `dir`.
    private func costFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        let meta = dir.appendingPathComponent("meta.json")
        if fm.fileExists(atPath: meta.path) { files.append(meta) }
        let variants = (try? fm.contentsOfDirectory(
            at: variantsDir(in: dir), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        for variant in variants.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let sidecar = variant.appendingPathComponent("variant.json")
            if fm.fileExists(atPath: sidecar.path) { files.append(sidecar) }
        }
        return files
    }

    /// The `cost` stored in a `meta.json` or a `variant.json`, if it decodes.
    private static func storedCost(at url: URL) -> CostBreakdown? {
        if url.lastPathComponent == "meta.json" {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (try? makeDecoder().decode(MeetingMetadata.self, from: data))?.cost
        }
        return (try? TranscriptVariantInfo(contentsOf: url))?.cost
    }

    // MARK: - Helpers

    /// A unique, sortable meeting directory under `baseDir`, named
    /// `meeting-yyyy-MM-dd-HHmmss`. If that already exists (e.g. two recordings
    /// started within the same second), `-2`, `-3`, … is appended. The directory
    /// is NOT created here — `save(in:)` creates it on write.
    ///
    /// This replaces the old "slug of the meeting title" naming, which was
    /// date-only for live recordings and therefore overwrote any earlier meeting
    /// from the same day. The human title still lives in `meta.json`.
    public static func uniqueMeetingDirectory(in baseDir: URL, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = "meeting-\(formatter.string(from: date))"

        let fm = FileManager.default
        var candidate = baseDir.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = baseDir.appendingPathComponent("\(base)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    /// Renders transcript utterances as "Name: text" lines (one per line),
    /// preferring the resolved speaker name and falling back to the speaker id.
    static func renderTranscriptLines(_ transcript: Transcript) -> String {
        transcript.utterances.map { utterance in
            let name = utterance.speakerName ?? utterance.speakerId
            return "\(name): \(utterance.text)"
        }
        .joined(separator: "\n")
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // `.withoutEscapingSlashes`: model ids and paths carry `/`, these files
        // are read and hand-edited by people, and every reader decodes both forms.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

/// Sidecar (`variants/<tier>/variant.json`) carrying the transcript-derived
/// `meta.json` fields that swap when a variant is (de)activated. Keys are
/// acronym-free so they round-trip under the snake_case strategies; `cost`
/// reuses `CostBreakdown`'s explicit CodingKeys.
public struct TranscriptVariantInfo: Codable, Sendable {
    public var transcriptTier: String?
    public var model: String?
    /// `AIProvider`'s raw value or `unknownProvider`; none in a file of 0.10.0 and older.
    public var summaryProvider: String?
    public var languageCode: String?
    public var cost: CostBreakdown?
    /// `MeetingStatus.outdatedSummary` of this transcript and summary.
    public var outdatedSummary: Bool?
    /// Beside a model whose AI nobody wrote down.
    static let unknownProvider = "unknown"
    /// The last try at this version's summary failed (`MeetingStatus.failure`).
    public var summaryFailure: MeetingFailure?

    public init(
        transcriptTier: String?,
        model: String? = nil,
        summaryProvider: String? = nil,
        languageCode: String? = nil,
        cost: CostBreakdown? = nil,
        outdatedSummary: Bool? = nil,
        summaryFailure: MeetingFailure? = nil
    ) {
        self.transcriptTier = transcriptTier
        self.model = model
        self.summaryProvider = summaryProvider
        self.languageCode = languageCode
        self.cost = cost
        self.outdatedSummary = outdatedSummary
        self.summaryFailure = summaryFailure
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        transcriptTier = try values.decodeIfPresent(String.self, forKey: .transcriptTier)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        summaryProvider = try values.decodeIfPresent(String.self, forKey: .summaryProvider)
        languageCode = try values.decodeIfPresent(String.self, forKey: .languageCode)
        cost = try values.decodeIfPresent(CostBreakdown.self, forKey: .cost)
        outdatedSummary = try values.decodeIfPresent(Bool.self, forKey: .outdatedSummary)
        // A later Kleoth can know other steps: only the failure is dropped.
        summaryFailure = try? values.decodeIfPresent(MeetingFailure.self, forKey: .summaryFailure)
    }

    /// Dates as in `status.json`, for `summaryFailure`.
    init(contentsOf url: URL) throws {
        let decoder = MeetingStore.makeDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self = try decoder.decode(Self.self, from: Data(contentsOf: url))
    }

    func write(to url: URL) throws {
        let encoder = MeetingStore.makeEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// Errors thrown by `MeetingStore`'s variant operations.
public enum MeetingStoreError: Error, LocalizedError, Equatable {
    /// `activateVariant` was asked for a tier with no archived transcript.
    case variantNotFound(tier: String)
    /// The meeting has no `meta.json` to carry the swapped variant fields.
    case metadataMissing
    /// `transcript.before-relabel.json` holds other words than `transcript.json`.
    case staleRelabelBackup
    /// The transcript in the folder can't be put away, so no other is written.
    case transcriptNotPutAway(folder: String)
    /// The same, for a file of it.
    case transcriptFileUnreadable(String)
    /// A file or a folder a save changes, by its path in the meeting's folder.
    case locked(String)
    /// The new transcript is written, but not in its place.
    case transcriptUnsaved(file: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .variantNotFound(let tier):
            return "No saved \(TranscriptTier.label(tier)) transcript exists for this meeting."
        case .metadataMissing:
            return "The meeting has no metadata file to update."
        case .staleRelabelBackup:
            return "\(MeetingStore.relabelBackupName) belongs to an earlier transcript of this meeting. Move it away to re-label this one."
        case .transcriptNotPutAway(let folder):
            return "\"\(folder)\" is not a folder Kleoth can write to."
        case .transcriptFileUnreadable(let file):
            return "\"\(file)\" can't be read."
        case .locked(let name):
            return "\"\(name)\" is locked in Finder."
        case .transcriptUnsaved(let file, let reason):
            return "The new transcript is not lost: it is in \"\(file)\" in the meeting's folder. \(reason)"
        }
    }
}
