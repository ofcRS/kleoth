import SwiftUI
import AppKit
import QuickLook
import KleothCore

/// Detail pane for a single meeting: the cover across the top, the title and
/// TL;DR, the chip row, the audio player, the rendered summary + transcript in
/// one scroll, and toolbar actions (reveal in Finder, copy the summary or file
/// paths, rename speakers, transcribe with the other engine, delete).
struct MeetingDetailView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    @Environment(\.openSettings) private var openSettings

    let meeting: RecentMeeting

    @State private var transcript: Transcript?
    @State private var summary: MeetingSummary?
    @State private var metadata: MeetingMetadata?
    /// Used only on the rare error path: on-disk `summary.md` shown as plain text
    /// when the structured summary can't be loaded. Empty in the normal case
    /// (the structured `MeetingSummaryView` renders instead).
    @State private var fallbackMarkdown: String = ""
    @State private var loadError: String?
    @State private var showRename = false
    @State private var confirmDelete = false
    @State private var confirmRemoval = false
    @State private var copied = false
    /// Reverts the copy button's "Copied!" checkmark; cancelled and restarted on
    /// every copy so the checkmark stays visible a full beat from the last one.
    @State private var copiedResetTask: Task<Void, Never>?
    /// Whether this meeting has no transcript on disk yet (audio-only). Decided in
    /// `reload()` from the disk, not the (possibly stale) `meeting.isProcessed`
    /// flag, so an in-place transcribe surfaces the result without a relaunch.
    @State private var isUnprocessed = false
    /// Every transcript tier on disk for this meeting — the active one plus any
    /// archived `variants/<tier>/` sets. More than one turns the tier badge into
    /// a switcher menu; refreshed by `reload()` (i.e. with `contentRevision`).
    @State private var availableTiers: [String] = []
    /// The cover to show full size in the Quick Look panel; set by a click on
    /// the band (`MeetingCoverBand`), cleared by the panel closing, by the
    /// picture going away (Remove Cover while the panel is open), and by the
    /// picture changing under the same URL (New Cover).
    @State private var previewURL: URL?

    var body: some View {
        // The pane's width drives the band's height (`CoverHeroGeometry`); the
        // reader sits at the page level, never inside the scroll content.
        GeometryReader { geometry in
            // One scroll for every state of the page: the band, the title
            // block, the player and banners, then the content — so they move
            // together, and the band can lag the page. One tree, too: the
            // player keeps its identity (and its playback) when a meeting
            // finishes transcribing, loses its transcript or restores a
            // variant. At rest the band's top is `.scrollView` minY 0: the
            // toolbar's top inset is outside that space (probed on macOS 26,
            // plan 2026-09-25 Task 6 report, A.5), so the band starts under
            // the toolbar and is not stretched.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(paneWidth: geometry.size.width)
                    VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                        pageChrome
                        pageContent
                    }
                    .padding([.horizontal, .bottom])
                }
                // The unprocessed and load-error states (plan 2026-09-25
                // `## Design` 7) centre in the height the header leaves
                // (`maxHeight: .infinity`) when the page fits, and the page
                // scrolls when it doesn't: a reverted meeting keeps its cover
                // (§3.5), and a band up to 400 pt tall above "Not transcribed."
                // would otherwise push the Transcribe buttons below the
                // bottom of a default-size window.
                .frame(minHeight: centresContent ? geometry.size.height : nil, alignment: .top)
            }
            .kleothSoftScrollEdge()
            // Not beside Delete's dialog below: one of two on the same view never opens.
            .confirmationDialog(SettingsText.removeTranscripts(1), isPresented: $confirmRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { controller.removeTranscriptions([meeting]) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SettingsText.removeGoesToTrash)
            }
        }
        .frame(minWidth: 440, minHeight: 320)
        .navigationTitle(meeting.title)
        .toolbar { toolbarContent }
        .quickLookPreview($previewURL)
        // Remove Cover (or a Trash move from Finder) while the panel is open:
        // the URL now points into the Trash. New Cover keeps the URL but
        // changes the picture. Either way, close the panel.
        .onChange(of: meeting.coverImageURL) { _, _ in previewURL = nil }
        .onChange(of: meeting.coverModifiedAt) { _, _ in previewURL = nil }
        .onAppear(perform: reload)
        // Reload from disk when this meeting's content changes in place (speaker
        // rename, re-transcribe, re-summarize). The detail's view identity is
        // pinned with `.id(meeting.id)`, so `onAppear` fires only once and a pure
        // rename changes no `RecentMeeting` field — without this reactive signal
        // the new names would surface only after the app is relaunched.
        .onChange(of: controller.contentRevision) { _, _ in reload() }
        .onDisappear { copiedResetTask?.cancel() }
        .sheet(isPresented: $showRename) {
            if let transcript {
                SpeakerRenameView(
                    meetingDir: meeting.directory,
                    transcript: transcript,
                    onSaved: { reload() }
                )
                .environmentObject(controller)
            }
        }
        .confirmationDialog(
            "Move “\(meeting.title)” to the Trash?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) { controller.deleteMeeting(meeting) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The whole meeting folder — audio, transcript, and summary — goes to the Trash.")
        }
    }

    /// Whether the page's content is a centred state that fills the pane.
    private var centresContent: Bool { isUnprocessed || loadError != nil }

    /// What the page shows under the header and its chrome: the "Not
    /// transcribed." state, the load error, the rare plain-text fallback,
    /// or the rendered summary + transcript.
    @ViewBuilder
    private var pageContent: some View {
        if isUnprocessed {
            unprocessedState
        } else if let loadError {
            ContentUnavailableCompat(
                title: "Could not load meeting",
                systemImage: "exclamationmark.triangle",
                message: loadError
            )
        } else if !fallbackMarkdown.isEmpty {
            // Rare error path: the structured summary couldn't be loaded, but
            // a pre-rendered summary.md exists on disk — show it as plain text.
            Text(fallbackMarkdown)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MeetingSummaryView(summary: summary, transcript: transcript, showsTLDR: false)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What the page shows between the header and its content: the audio
    /// player, the in-flight banner and the last failure's card — the same
    /// three views as before, now scroll content.
    @ViewBuilder
    private var pageChrome: some View {
        if let audio = audioURL {
            MeetingAudioPlayer(url: audio, revision: controller.contentRevision)
        }
        // Live progress while THIS (already-transcribed) meeting is being
        // upgraded with ElevenLabs Scribe or summarized: a determinate bar
        // during the audio upload, indeterminate while Scribe works server-side.
        // Keyed to this meeting's folder — other meetings processing in the
        // background don't banner here. The unprocessed state shows its own spinner.
        if controller.isProcessingMeeting(meeting.directory) && !isUnprocessed {
            transcriptionProgressBanner
        }
        // What failed or is missing, one card each. A run hides the last
        // failure; what is wrong with the sound stays (`MeetingCondition`).
        ForEach(condition.notes) { note in
            noteCard(note)
        }
        // After this meeting (design 2026-12-06 §9): only with a summary, the trigger.
        if summary != nil {
            AfterMeetingActionsView(directory: meeting.directory, waitsForSummary: meeting.status.outdatedSummary)
        }
    }

    // MARK: - Header

    /// The page's header (plan 2026-09-25 `## Design` 1–2, 6): the cover across
    /// the full width when the meeting has one and covers are shown, then the
    /// title, the TL;DR as the headline, and the wrapping chip row — on the page
    /// background, no card. Deliberately money-free — per-meeting costs stay in
    /// `meta.json`, and account usage lives in Settings → Usage.
    @ViewBuilder
    private func hero(paneWidth: CGFloat) -> some View {
        // `summary` is this view's loaded state, not the list's `hasSummary`:
        // a summary that just landed enables Draw Cover on the same
        // `contentRevision` reload that shows it.
        if covers.showsCovers, let picture = meeting.coverImageURL {
            MeetingCoverBand(
                meeting: meeting, picture: picture, width: paneWidth, hasSummary: summary != nil,
                previewURL: $previewURL
            )
            coverRating(isWide: paneWidth > 640)
        }
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            Text(meeting.title)
                .font(.title.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let headline {
                Text(headline)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            metaChipRow
                .padding(.top, KleothMetrics.spacingXS)
            if saysNoAI { noAILine(SettingsText.noAI) }
        }
        .padding(.horizontal)
        .padding(.top, KleothMetrics.spacingL)
        .padding(.bottom, KleothMetrics.spacingM)
    }

    /// The rating row right under the cover: a question for a new cover, the
    /// stars for a rated one, nothing for any other (`CoverRatingState`).
    @ViewBuilder
    private func coverRating(isWide: Bool) -> some View {
        switch covers.ratingState(for: meeting.directory) {
        case .none, .dismissed:
            EmptyView()
        case .ask(let record):
            ratingRow(record, nil, isWide: isWide)
        case .rated(let record, let rating):
            ratingRow(record, rating, isWide: isWide)
        }
    }

    private func ratingRow(_ record: CoverRecord, _ rating: CoverRating?, isWide: Bool) -> some View {
        CoverRatingRow(
            directory: meeting.directory, record: record, rating: rating,
            draft: covers.ratingDraft(for: record, in: meeting.directory), isWide: isWide
        )
        .id(record.createdAt)
        .padding(.horizontal)
        .padding(.top, KleothMetrics.spacingM)
    }

    /// The TL;DR, when the summary has one: the headline under the title.
    private var headline: String? {
        guard let tldr = summary?.tldr.trimmingCharacters(in: .whitespacesAndNewlines), !tldr.isEmpty else { return nil }
        return tldr
    }

    /// The wrapping row of metadata chips that sits under the title.
    @ViewBuilder
    private var metaChipRow: some View {
        KleothFlowLayout(spacing: KleothMetrics.spacingS) {
            KleothPill(dateTimeChip, systemImage: "calendar")
            if let duration = MeetingFormat.duration(meeting.durationSecs ?? metadata?.cost?.audioDurationSecs) {
                KleothPill(duration, systemImage: "clock")
            }
            if let size = MeetingFormat.fileSize(meeting.sizeBytes) {
                KleothPill(size, systemImage: "internaldrive")
            }
            // The model that wrote the summary, so only beside one: `meta.json`
            // from an older failed run still names the model that failed.
            if summary != nil, let model = metadata?.model, !model.isEmpty {
                KleothPill(model, systemImage: "sparkles")
            }
            if let tier = metadata?.transcriptTier {
                if availableTiers.count > 1 {
                    tierSwitcher(activeTier: tier)
                } else {
                    KleothTierBadge(isSOTA: TranscriptTier.isSOTA(tier))
                }
            }
            // Nothing runs, and no card below says so with its Try Again.
            if hasNoSummary, !saysNoAI {
                KleothPill("No summary", systemImage: "doc.text", tint: KleothPalette.pendingTint)
                summarizeButton
            }
            // The cover's control when there is no picture (the band has its
            // own menu): Draw Cover / No cover / Cover failed / a spinner.
            if covers.showsCovers, meeting.coverImageURL == nil {
                MeetingCoverChip(meeting: meeting, hasSummary: summary != nil)
            }
        }
    }

    /// Summarizes this meeting in place on the current summary provider.
    private var summarizeButton: some View {
        let availability = summarizeAvailability
        // As drawn: the click sends to nobody the tooltip doesn't name.
        let receiver = shownReceiver
        return Button("Summarize") {
            Task { await controller.summarize(meeting, receiver: receiver) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!availability.isEnabled)
        .help(availability.help)
        // The AI named is the one Automatic comes to now, not at launch.
        .task { await controller.refreshProviderStatus() }
    }

    private var condition: MeetingCondition { controller.condition(of: meeting) }

    /// The AI that would write a summary now.
    private var summaryAI: AIInUse { controller.aiInUse(.summary) }

    /// Who the page says gets the transcript, for the click to check.
    private var shownReceiver: SummaryReceiver {
        SummaryReceiver(summaryAI, localServer: controller.settings.effectiveProviderSettings.localServerURL)
    }

    /// A transcript without a summary, and nothing running or failed about it.
    private var hasNoSummary: Bool {
        summary == nil && transcript != nil && condition.state == .noSummary
    }

    /// No summary because no AI is set up: said in one line, instead of the
    /// chip and a Summarize that can't run. Not while providers are looked up.
    private var saysNoAI: Bool {
        hasNoSummary && summaryAI == .notSetUp
    }

    private func noAILine(_ text: String) -> some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Text(text)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider)
                NSApplication.shared.activate(ignoringOtherApps: true)
                openSettings()
            }
            .controlSize(.small)
        }
        .font(.callout)
    }

    /// Whether Summarize can run now, and its tooltip. Disabled while this
    /// meeting is busy, and when no provider resolves for summaries — the
    /// tooltip then gives the provider's reason instead of a click that can
    /// only fail. A `nil` status means detection hasn't finished yet: stay
    /// enabled, since `summarize(_:)` resolves the provider itself and says on
    /// this meeting's card who would get the transcript, or why nobody can.
    private var summarizeAvailability: (isEnabled: Bool, help: String) {
        let isBusy = controller.isProcessingMeeting(meeting.directory)
        switch controller.providerStatus?.summary {
        case let .failure(error)?:
            return (false, obstacle(to: .summarize) ?? error.localizedDescription)
        case let .success(selection)?:
            return (!isBusy, "Summarize with \(selection.provider.displayName)")
        case nil:
            return (!isBusy, "Summarize with your AI")
        }
    }

    /// Why this Try Again could only fail now.
    private func obstacle(to retry: MeetingRetry) -> String? {
        retry.obstacle(summary: controller.providerStatus?.summary,
                       pick: controller.settings.effectiveProviderSettings.pick, hasCloudKey: controller.hasElevenLabsKey)
    }

    /// The tier badge as a menu when more than one transcript variant exists on
    /// disk — picking a tier swaps the active transcript/summary set in place.
    private func tierSwitcher(activeTier: String) -> some View {
        Menu {
            ForEach(availableTiers, id: \.self) { tier in
                Button {
                    controller.switchVariant(meeting, to: tier)
                } label: {
                    if tier == activeTier {
                        Label(TranscriptTier.label(tier), systemImage: "checkmark")
                    } else {
                        Text(TranscriptTier.label(tier))
                    }
                }
                .disabled(tier == activeTier)
            }
        } label: {
            KleothTierBadge(isSOTA: TranscriptTier.isSOTA(activeTier))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(controller.isProcessingMeeting(meeting.directory))
        .help("Switch between this meeting's transcripts (one per engine)")
    }

    /// "May 31, 2026 · 5:26 PM" (or just the date when the start time is unknown).
    private var dateTimeChip: String {
        let dateStr = metadata?.date ?? meeting.date
        if let time = MeetingFormat.time(meeting) {
            return "\(dateStr) · \(time)"
        }
        return dateStr
    }

    // MARK: - Transcription progress

    /// What runs on this meeting now: a determinate bar during its upload
    /// (`transcriptionProgress`), else a spinner, or a clock while it waits.
    private var transcriptionProgressBanner: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            HStack(spacing: KleothMetrics.spacingS) {
                if condition.state == .waiting {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                } else if uploadProgress == nil {
                    ProgressView().controlSize(.small)
                }
                Text(workText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            if let uploadProgress {
                ProgressView(value: uploadProgress)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kleothCard(padding: KleothMetrics.spacingM)
    }

    /// The upload's fraction, only while this meeting is transcribed: the
    /// queue runs one job at a time, so the upload is then its own.
    private var uploadProgress: Double? {
        condition.state == .transcribing ? controller.transcriptionProgress : nil
    }

    /// Never the shared status line, which may be about another meeting.
    private var workText: String {
        switch condition.state {
        case .waiting: return SettingsText.waiting
        case .saving: return "Saving…"
        case .summarizing: return "Writing the summary…"
        default: return uploadProgress.map { "Uploading to ElevenLabs… \(Int($0 * 100))%" } ?? "Transcribing…"
        }
    }

    // MARK: - Notes

    /// What failed or is missing, dismissible, with Try Again when the same
    /// step can be run again, and beside it what that sends and to whom.
    private func noteCard(_ note: MeetingNote) -> some View {
        let tint = note.kind == .failure || note.kind == .message ? KleothPalette.failureTint : KleothPalette.pendingTint
        return HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                Text(note.title)
                    .font(note.detail == nil ? .callout : .callout.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = note.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let retry = note.retry {
                    Group {
                        // Try Again could only fail.
                        if retry == .summarize, summaryAI == .notSetUp { noAILine(SettingsText.noAISetUp) } else { tryAgain(retry) }
                    }
                    .padding(.top, KleothMetrics.spacingXS)
                }
            }
            Spacer(minLength: 0)
            Button {
                controller.dismiss(note, in: meeting.directory)
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(KleothMetrics.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusCard, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: KleothMetrics.hairline)
        )
    }

    private func tryAgain(_ retry: MeetingRetry) -> some View {
        let obstacle = obstacle(to: retry)
        let localServer = controller.settings.effectiveProviderSettings.localServerURL
        // As drawn: the click sends to nobody this line doesn't name.
        let receiver = shownReceiver
        return HStack(spacing: KleothMetrics.spacingS) {
            Button("Try Again") {
                Task { await controller.retry(retry, meeting, receiver: receiver) }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(obstacle != nil)
            if let line = obstacle ?? retry.sends(
                summaryAI: summaryAI, localServer: localServer, personalContext: controller.settings.personalContext) {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // The AI named is the one Automatic comes to now, not at launch.
        .task { await controller.refreshProviderStatus() }
    }

    // MARK: - Unprocessed (audio-only) state

    @ViewBuilder
    private var unprocessedState: some View {
        if controller.isProcessingMeeting(meeting.directory) {
            // Queued or running — the content fills in by itself
            // (`contentRevision` reloads this view on save).
            VStack(spacing: KleothMetrics.spacingM) {
                if condition.state == .waiting {
                    Image(systemName: "clock")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                } else if uploadProgress == nil {
                    ProgressView()
                        .controlSize(.large)
                }
                Text(workText)
                    .font(.headline)
                if let uploadProgress {
                    ProgressView(value: uploadProgress)
                        .frame(maxWidth: 320)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else {
            VStack(spacing: KleothMetrics.spacingM) {
                if let image = KleothAssets.illustration(.notTranscribed) {
                    KleothIllustration(image: image, size: 120)
                } else {
                    Image(systemName: "waveform.badge.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
                Text("Not transcribed.")
                    .font(.headline)
                Text("This recording is saved. Transcribe it on-device for free, or in the cloud with ElevenLabs Scribe.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await controller.transcribeSaved(meeting) }
                } label: {
                    Label("Transcribe", systemImage: "sparkles")
                        .padding(.horizontal, KleothMetrics.spacingS)
                }
                .kleothProminentButton()
                .controlSize(.large)
                Button {
                    Task { await controller.fullyTranscribe(meeting) }
                } label: {
                    Label("Transcribe in cloud", systemImage: "cloud")
                        .padding(.horizontal, KleothMetrics.spacingS)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!controller.hasElevenLabsKey)
                .help(controller.hasElevenLabsKey
                      ? "Transcribe in the cloud with ElevenLabs Scribe — higher accuracy, diarized."
                      : "Add an ElevenLabs API key in Settings to enable.")
                // Crash-mid-switch recovery: the root transcript is gone but an
                // archived variant survived on disk — offer to restore it
                // instead of paying for a re-transcription.
                ForEach(availableTiers, id: \.self) { tier in
                    Button {
                        controller.switchVariant(meeting, to: tier)
                    } label: {
                        Label(
                            "Restore \(TranscriptTier.label(tier)) transcript",
                            systemImage: "arrow.uturn.backward"
                        )
                        .padding(.horizontal, KleothMetrics.spacingS)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            // Playback is handled by the inline MeetingAudioPlayer; the toolbar
            // keeps the file/share/edit actions. `.help` gives every icon-only
            // button an accessible hint.
            Button { revealInFinder() } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .help("Show the meeting folder in Finder")
            // Copy actions: the rendered summary as Markdown, or the on-disk file
            // paths (handy for piping a meeting into other tools).
            Menu {
                Button("Copy Summary") { copySummary() }
                    .disabled(summary == nil)
                Divider()
                Button("Copy Transcript Path") { copyPath("transcript.md") }
                    .disabled(!hasFile("transcript.md"))
                Button("Copy Summary Path") { copyPath("summary.md") }
                    .disabled(!hasFile("summary.md"))
            } label: {
                Label(copied ? "Copied!" : "Copy", systemImage: copied ? "checkmark" : "doc.on.clipboard")
            }
            .help("Copy the summary as Markdown, or the transcript/summary file path")
            Button { showRename = true } label: {
                Label("Rename speakers", systemImage: "person.2")
            }
            // Not while a run owns the folder: a Summarize or pipeline run
            // rewrites the same files, and the rename would race it.
            .disabled(transcript == nil || (transcript?.utterances.isEmpty ?? true)
                      || controller.isProcessingMeeting(meeting.directory))
            .help("Assign names to the detected speakers")
            // Each engine's action shows only while NO variant from that engine
            // exists anywhere (active or archived) — once both exist, the tier
            // badge's switcher menu is the way to move between them.
            if !availableTiers.contains(TranscriptTier.sotaScribe) {
                Button { Task { await controller.fullyTranscribe(meeting) } } label: {
                    Label("Fully transcribe", systemImage: "sparkles")
                }
                // Gated per-meeting: other meetings processing in the background
                // don't block this one (jobs queue up and run one at a time).
                .disabled(controller.isProcessingMeeting(meeting.directory) || !controller.hasElevenLabsKey)
                .help(controller.hasElevenLabsKey
                      ? "Re-transcribe in the cloud with ElevenLabs Scribe — higher accuracy, diarized."
                      : "Add an ElevenLabs API key in Settings to enable.")
            }
            if transcript != nil, !availableTiers.contains(TranscriptTier.local) {
                Button { Task { await controller.transcribeOnDevice(meeting) } } label: {
                    Label("Transcribe on device", systemImage: "desktopcomputer")
                }
                .disabled(controller.isProcessingMeeting(meeting.directory))
                .help("Re-transcribe with the free on-device engine — the current transcript is kept as a variant.")
            }
            Button { confirmRemoval = true } label: {
                Label("Remove Transcription…", systemImage: "text.badge.minus")
            }
            .disabled(isUnprocessed || controller.isProcessingMeeting(meeting.directory))
            .help("Revert to the saved audio — the transcript and summary move to the Trash; the title and recording stay.")
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("Delete", systemImage: "trash")
            }
            .help("Move this meeting to the Trash")
        }
    }

    /// The best available audio file co-located with the meeting, if any. Shares
    /// the single lookup in `RecordingController` so the two never diverge.
    private var audioURL: URL? {
        RecordingController.meetingAudioURL(in: meeting.directory)
    }

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([meeting.directory])
    }

    // MARK: - Loading

    private func reload() {
        copiedResetTask?.cancel()
        copied = false
        metadata = loadMetadata()
        let store = MeetingStore(baseDir: meeting.directory.deletingLastPathComponent())
        // Computed before the unprocessed early-return: after a crashed variant
        // switch the root has no transcript but archived variants survive, and
        // the unprocessed state offers to restore them.
        availableTiers = store.availableVariantTiers(in: meeting.directory)

        // Decide from the disk, not the handed-in `meeting.isProcessed` flag:
        // transcribing an audio-only meeting in place writes transcript.json, and
        // the reactive `contentRevision` reload must reflect that immediately even
        // if the RecentMeeting value we were passed is momentarily stale. No
        // transcript file → genuinely audio-only ("Not transcribed.").
        let transcriptURL = meeting.directory.appendingPathComponent("transcript.json")
        guard FileManager.default.fileExists(atPath: transcriptURL.path) else {
            transcript = nil
            summary = nil
            fallbackMarkdown = ""
            loadError = nil
            isUnprocessed = true
            return
        }

        do {
            // `loadTranscript` applies speakers.json, so utterances already carry
            // You/Them names — the structured view renders them natively.
            transcript = try store.loadTranscript(in: meeting.directory)
            summary = try store.loadSummary(in: meeting.directory)
            fallbackMarkdown = ""
            loadError = nil
            isUnprocessed = false
        } catch {
            // transcript.json exists but couldn't be decoded: fall back to any
            // pre-rendered summary.md (plain text), else surface the error.
            transcript = nil
            summary = nil
            isUnprocessed = false
            if let onDisk = try? String(
                contentsOf: meeting.directory.appendingPathComponent("summary.md"),
                encoding: .utf8
            ) {
                fallbackMarkdown = onDisk
                loadError = nil
            } else {
                fallbackMarkdown = ""
                loadError = error.localizedDescription
            }
        }
    }

    private func loadMetadata() -> MeetingMetadata {
        let url = meeting.directory.appendingPathComponent("meta.json")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let data = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(MeetingMetadata.self, from: data) {
            return decoded
        }
        return MeetingMetadata(title: meeting.title, date: meeting.date)
    }

    // MARK: - Copy actions

    private func copySummary() {
        guard let summary, let metadata else { return }
        // The rendered summary as Markdown (TL;DR → Summary → Action Items →
        // Per-Speaker Highlights), without the full transcript.
        let text = MarkdownRenderer.render(
            summary: summary,
            transcript: transcript ?? Transcript(utterances: [], languageCode: nil, durationSecs: nil),
            metadata: metadata,
            includeTranscript: false
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        flashCopied()
    }

    /// Copies the absolute path of a file in the meeting folder (e.g.
    /// `transcript.md`) — handy for handing a meeting to other tools.
    private func copyPath(_ filename: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(meeting.directory.appendingPathComponent(filename).path, forType: .string)
        flashCopied()
    }

    /// Shows the "Copied!" checkmark, then reverts it after a short beat. Rapid
    /// repeated copies cancel-and-restart the reset so the checkmark stays a
    /// full 1.5 s from the most recent copy.
    private func flashCopied() {
        copiedResetTask?.cancel()
        copied = true
        copiedResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    /// Whether `filename` exists in this meeting's folder.
    private func hasFile(_ filename: String) -> Bool {
        FileManager.default.fileExists(atPath: meeting.directory.appendingPathComponent(filename).path)
    }
}