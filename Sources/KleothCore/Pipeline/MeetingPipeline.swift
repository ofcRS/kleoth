import Foundation

/// End-to-end pipeline: transcribe an audio file, optionally summarize it,
/// and persist the results.
public struct MeetingPipeline {
    public let transcriber: any Transcriber
    public let summarizer: Summarizer?
    public let store: MeetingStore

    public init(transcriber: any Transcriber, summarizer: Summarizer?, store: MeetingStore) {
        self.transcriber = transcriber
        self.summarizer = summarizer
        self.store = store
    }

    /// The part of a run that takes time.
    public enum Phase: Sendable { case transcribing, summarizing }

    /// Runs the full pipeline for one meeting.
    ///
    /// 1. Transcribe the audio with Scribe.
    /// 2. Normalize the raw response into a `Transcript`.
    /// 3. If a `speakers.json` already exists for this meeting, apply it so the
    ///    transcript carries real names through summarization and rendering.
    /// 4. If `summarize` is requested and a summarizer is configured, produce a
    ///    `MeetingSummary`.
    /// 5. Render Markdown and persist all artifacts. The saved metadata keeps
    ///    `model` and `summaryProvider` only when this run wrote a summary.
    ///
    /// `personalContext`: the block the summary request carries
    /// (`PersonalContext.prepare`; nil = none, the request unchanged). A
    /// written summary records it in `context.json` — or, with none, removes
    /// a stale one (`PersonalContext.recordSummary`).
    ///
    /// `onPhase` is called as each part starts, off the main actor.
    public func run(
        audioFile: URL,
        metadata: MeetingMetadata,
        options: ScribeOptions,
        summarize: Bool,
        meetingDir: URL? = nil,
        personalContext: PersonalContextBlock? = nil,
        onPhase: (@Sendable (Phase) -> Void)? = nil
    ) async throws -> (transcript: Transcript, summary: MeetingSummary?, meetingDir: URL, cost: CostBreakdown, summaryError: String?) {
        // Resolve the destination folder up front. For a live recording the
        // caller passes the folder the audio was captured into, so transcript and
        // audio stay together; otherwise derive a fresh, collision-free folder.
        let dir = meetingDir ?? MeetingStore.uniqueMeetingDirectory(in: store.baseDir)

        // 1. Transcribe with the configured engine (Scribe, or on-device local).
        onPhase?(.transcribing)
        let raw = try await transcriber.transcribe(fileURL: audioFile, options: options)

        // 2. Normalize (by the tier the caller stamped: on device, turns split
        //    where the other channel spoke in a pause).
        var transcript = TranscriptNormalizer.normalize(raw, tier: metadata.transcriptTier)

        // 3. Apply an existing speaker map, if one was saved for this meeting.
        let speakerMap = loadExistingSpeakerMap(in: dir)
        if let speakerMap {
            transcript = SpeakerMapper.apply(speakerMap, to: transcript)
        }

        // 4. Summarize (optional).
        var summary: MeetingSummary?
        var summaryUSD = 0.0
        var summaryError: String?
        var contextLeftOut: String?
        if summarize, var summarizer {
            // Near the token guard the block gives way (and `context.json` says so).
            if summarizer.carry(background: personalContext?.text, transcript: transcript, metadata: metadata) {
                contextLeftOut = PersonalContextRecord.transcriptTooLong
            }
            onPhase?(.summarizing)
            do {
                let result = try await summarizer.summarize(transcript: transcript, metadata: metadata)
                summary = result.summary
                summaryUSD = result.costUSD
            } catch {
                // Best-effort: a summary failure (e.g. a provider/data-policy
                // error) must never discard a good transcript. Record the reason
                // and persist the transcript anyway. `localizedDescription` is
                // meaningful now that the summarizer/OpenRouter errors conform to
                // LocalizedError (vs. the old raw `\(error)` enum dump).
                summaryError = error.localizedDescription
            }
        }

        // 5. Compute cost and stamp it onto the metadata before persisting.
        // Prefer the audio file's wall-clock duration: Scribe's multichannel
        // response reports `audio_duration_secs` summed across channels (≈2×),
        // so the file is the reliable source. Fall back to the response when the
        // file can't be probed (e.g. imported/synthesized transcripts).
        let durationSecs = AudioProbe.durationSeconds(of: audioFile) ?? transcript.durationSecs
        // Scribe bills a surcharge on a request that carries keyterms (the
        // personal dictionary), as dictation counts it. An on-device engine
        // costs nothing either way.
        let surcharge = options.keyterms.isEmpty ? 1 : DictationDefaults.keytermSurchargeMultiplier
        let transcriptionUSD = transcriber.usdPerHour * (durationSecs ?? 0) / 3600 * surcharge
        let cost = CostBreakdown(
            transcriptionUSD: transcriptionUSD,
            summaryUSD: summaryUSD,
            audioDurationSecs: durationSecs
        )

        var finalMetadata = metadata
        finalMetadata.cost = cost
        // `summaryProvider` documents the provider that produced `summary.json`
        // (and `model` its model), so a run that wrote none must not name one.
        if summary == nil {
            finalMetadata.model = nil
            finalMetadata.summaryProvider = nil
        }

        // Adopt the model's title only when the current one is an auto-generated
        // placeholder — a calendar- or user-supplied title is always kept — and
        // only a real one, never placeholder text (`MeetingNaming.titleToAdopt`).
        // Done before rendering, since the renderer uses `finalMetadata.title`.
        if let title = MeetingNaming.titleToAdopt(generated: summary?.title, replacing: finalMetadata.title) {
            finalMetadata.title = title
        }

        // 6. Render Markdown and persist.
        let markdown = MarkdownRenderer.render(
            summary: summary,
            transcript: transcript,
            metadata: finalMetadata,
            includeTranscript: true
        )

        let savedDir = try store.save(
            in: dir,
            raw: raw,
            transcript: transcript,
            summary: summary,
            summaryMarkdown: summary == nil ? nil : markdown,
            speakerMap: speakerMap,
            metadata: finalMetadata
        )
        if summary != nil {
            PersonalContext.recordSummary(personalContext, leftOut: contextLeftOut, metadata: finalMetadata, in: savedDir)
        }

        return (transcript, summary, savedDir, cost, summaryError)
    }

    // MARK: - Helpers

    /// Loads a `SpeakerMap` previously saved into this meeting's folder, if any,
    /// so a `rename` done before (re-)processing carries real names through
    /// summarization and rendering.
    private func loadExistingSpeakerMap(in dir: URL) -> SpeakerMap? {
        let url = dir.appendingPathComponent("speakers.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(SpeakerMap.self, from: data)
    }
}
