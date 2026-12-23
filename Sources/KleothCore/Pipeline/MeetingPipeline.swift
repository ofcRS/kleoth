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
    /// 4. Save the transcript, with metadata that names no summary model.
    /// 5. If `summarize` is requested and a summarizer is configured, produce a
    ///    `MeetingSummary`, render Markdown and save both; the metadata then
    ///    names `model` and `summaryProvider` and may take the summary's title.
    ///
    /// Throws only while the transcript is not saved; what goes wrong with the
    /// summary comes back as `summaryError`.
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

        // 4. Compute the transcription's cost.
        // Prefer the audio file's wall-clock duration: Scribe's multichannel
        // response reports `audio_duration_secs` summed across channels (≈2×),
        // so the file is the reliable source. Fall back to the response when the
        // file can't be probed (e.g. imported/synthesized transcripts).
        let durationSecs = AudioProbe.durationSeconds(of: audioFile) ?? transcript.durationSecs
        // Scribe bills a surcharge on a request that carries keyterms (the
        // personal dictionary), as dictation counts it. An on-device engine
        // costs nothing either way.
        let surcharge = options.keyterms.isEmpty ? 1 : DictationDefaults.keytermSurchargeMultiplier
        var cost = CostBreakdown(
            transcriptionUSD: transcriber.usdPerHour * (durationSecs ?? 0) / 3600 * surcharge,
            summaryUSD: 0,
            audioDurationSecs: durationSecs
        )

        // 5. Save the transcript before the summary is asked for: a quit while
        //    the summary is written must not lose it.
        // `summaryProvider` documents the provider that produced `summary.json`
        // (and `model` its model), so a run that wrote none must not name one.
        var transcriptMetadata = metadata
        transcriptMetadata.cost = cost
        transcriptMetadata.model = nil
        transcriptMetadata.summaryProvider = nil
        let savedDir = try store.save(
            in: dir,
            raw: raw,
            transcript: transcript,
            summary: nil,
            summaryMarkdown: nil,
            speakerMap: speakerMap,
            metadata: transcriptMetadata
        )
        guard summarize, var summarizer else { return (transcript, nil, savedDir, cost, nil) }

        // 6. Summarize and save the summary.
        // Near the token guard the block gives way (and `context.json` says so).
        var contextLeftOut: String?
        if summarizer.carry(background: personalContext?.text, transcript: transcript, metadata: metadata) {
            contextLeftOut = PersonalContextRecord.transcriptTooLong
        }
        onPhase?(.summarizing)
        do {
            let result = try await summarizer.summarize(transcript: transcript, metadata: metadata)
            let summary = result.summary
            cost.summaryUSD = result.costUSD

            var finalMetadata = metadata
            finalMetadata.cost = cost
            // Adopt the model's title only when the current one is an auto-generated
            // placeholder — a calendar- or user-supplied title is always kept — and
            // only a real one, never placeholder text (`MeetingNaming.titleToAdopt`).
            // Done before rendering, since the renderer uses `finalMetadata.title`.
            if let title = MeetingNaming.titleToAdopt(generated: summary.title, replacing: finalMetadata.title) {
                finalMetadata.title = title
            }
            let markdown = MarkdownRenderer.render(
                summary: summary,
                transcript: transcript,
                metadata: finalMetadata,
                includeTranscript: true
            )
            try store.save(
                in: dir,
                raw: nil,
                transcript: transcript,
                summary: summary,
                summaryMarkdown: markdown,
                speakerMap: speakerMap,
                metadata: finalMetadata
            )
            PersonalContext.recordSummary(personalContext, leftOut: contextLeftOut, metadata: finalMetadata, in: savedDir)
            return (transcript, summary, savedDir, cost, nil)
        } catch {
            // Best-effort: a summary that failed or could not be saved (e.g. a
            // provider/data-policy error) never fails the run: the transcript
            // is saved, and a run reported as failed would be paid for again.
            return (transcript, nil, savedDir, cost, MeetingProblem.reason(for: error))
        }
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
