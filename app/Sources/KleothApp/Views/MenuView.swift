import SwiftUI
import AppKit
import KleothCore

/// The menu-bar popover: a lean control surface — record, live status, session
/// cost, and the few most recent meetings. Full browsing lives in the History
/// window (opened from here), not in this cramped popover.
///
/// Visual direction is the shared "refined native macOS 26 Tahoe" system: the
/// record button is the single Liquid Glass hero (`kleothProminentButton`),
/// everything else sits on system materials and pulls spacing, color, and
/// building blocks from `KleothTheme` so the popover reads as one product with
/// the History/Detail windows.
struct MenuView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @EnvironmentObject private var updates: UpdaterController
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    /// How many recent meetings the popover surfaces before "Show all …".
    private let recentLimit = 5

    /// Quit pressed while background processing or a screen recording is
    /// running — confirm first.
    @State private var confirmQuit = false

    /// Transient acknowledgement for "Copy Path" on the last screen recording.
    @State private var copiedLastPath = false
    @State private var copiedResetTask: Task<Void, Never>?

    /// The calendar suggestion was answered (Enable or Not now): it never
    /// shows again (personal-context design §1).
    @AppStorage(Self.calendarSuggestionKey) private var calendarSuggestionDismissed = false
    static let calendarSuggestionKey = "dev.kleoth.calendar.suggestionDismissed"

    /// Whether the settings item could be read (the notice below the header).
    @ObservedObject private var settingsAccess = SettingsAccess.shared

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingL) {
            header

            SettingsUnavailableNotice(access: settingsAccess)

            SettingsWriteFailureNotice(access: settingsAccess)

            ForEach(controller.meetingsLeftOutside) { meeting in
                MeetingLeftOutsideNotice(meeting: meeting) {
                    controller.dismissMeetingLeftOutside(meeting)
                }
            }

            if !controller.consentAcknowledged {
                ConsentView()
                    .environmentObject(controller)
            }

            recordControl

            screenRecordingSection

            if let waiting = updates.waitingToInstall {
                updateWaitingNotice(waiting)
            } else if let update = updates.available {
                updateAvailableNotice(update)
            }

            if dictation.isEnabled && !dictation.isTrusted {
                dictationAccessNotice
            }

            if let until = dictation.pillHiddenUntil {
                pillHiddenNotice(until: until)
            }

            if showsCalendarSuggestion {
                calendarSuggestion
            }

            if !controller.isRecording && !controller.upcomingEvents.isEmpty {
                upNextSection
            }

            recentSection

            versionRow

            footer
        }
        .padding([.top, .horizontal], KleothMetrics.spacingL)
        // The popover window's large corner radius curves into the last row, so
        // the footer needs more room below than the sides to read as balanced.
        .padding(.bottom, KleothMetrics.spacingXL)
        .frame(width: 340)
        .onAppear {
            controller.loadRecentMeetings()
            // Access can change in System Settings while Kleoth runs; the list
            // loads off the main actor and is empty without access.
            Task { await controller.refreshUpcomingEvents() }
        }
    }

    // MARK: - Calendar

    /// One card while calendar access was never asked for, the consent notice
    /// is answered and the card was never dismissed. Never on a demo launch.
    private var showsCalendarSuggestion: Bool {
        !DemoMode.isOn && controller.consentAcknowledged && controller.calendarAccessUndetermined
            && !calendarSuggestionDismissed
    }

    private var calendarSuggestion: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            Label("Name meetings from your calendar", systemImage: "calendar")
                .font(.callout.weight(.medium))
            Text("A meeting takes its event's title and people, and today's next calls show here, ready to record. macOS asks once.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: KleothMetrics.spacingS) {
                Spacer(minLength: 0)
                Button("Not now") { calendarSuggestionDismissed = true }
                Button("Enable") {
                    calendarSuggestionDismissed = true
                    Task { await controller.requestCalendarAccess() }
                }
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kleothCard(padding: KleothMetrics.spacingM)
    }

    /// Today's next events (`RecordingController.upcomingEvents`): time, title
    /// and Record, which starts a meeting for that event. Nothing starts on
    /// its own; a fresh consent still goes through "Before you record".
    private var upNextSection: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            KleothSectionHeader("Up next", systemImage: "calendar")
            VStack(spacing: 0) {
                let events = controller.upcomingEvents
                ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                    HStack(spacing: KleothMetrics.spacingS) {
                        Text(event.isRunning(at: Date()) ? "Now" : event.start.formatted(date: .omitted, time: .shortened))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(event.isRunning(at: Date()) ? KleothPalette.recordingTint : .secondary)
                            .frame(width: 58, alignment: .leading)
                        Text(event.title)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: KleothMetrics.spacingS)
                        Button("Record") {
                            Task { await controller.start(origin: .calendar, event: event.key) }
                        }
                        .controlSize(.small)
                        .help("Start recording now; the meeting takes this event's title and people")
                    }
                    .padding(.horizontal, KleothMetrics.spacingS)
                    .padding(.vertical, KleothMetrics.spacingXS + 2)
                    if index < events.count - 1 {
                        Divider().padding(.leading, KleothMetrics.spacingM)
                    }
                }
            }
            .kleothCard(padding: KleothMetrics.spacingXS)
        }
    }

    // MARK: - Header

    /// App mark + wordmark with a one-line state subtitle, and the animated
    /// recording indicator pinned to the trailing edge while capturing.
    private var header: some View {
        HStack(spacing: KleothMetrics.spacingM) {
            appMark
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("Kleoth")
                    .font(.headline)
                headerSubtitleView
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: KleothMetrics.spacingS)

            if controller.isRecording {
                RecordingIndicator()
            }
        }
    }

    /// The brand mark for the popover header: the green-stone lyre drawn natively
    /// (`LyreMark`) on a quiet accent-washed tile — minimal and native, but still
    /// unmistakably Kleoth. (A full-color artwork chip was tried here and read as
    /// too heavy against the popover's material chrome.) The strings quiver while
    /// a meeting records and ripple while one transcribes; at rest they breathe,
    /// and the mark schedules nothing under Reduce Motion.
    private var appMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusChip, style: .continuous)
                .fill(Color.accentColor.opacity(0.22))
            LyreMark(motion: appMarkMotion)
                .frame(height: 22)
        }
    }

    private var appMarkMotion: LyreMotion {
        if controller.isRecording { return .recording }
        if controller.isProcessing { return .processing }
        return .idle
    }

    /// One quiet line under the wordmark reflecting the current state.
    ///
    /// Meeting text always wins (§2.3): meetings are the app's primary job, and
    /// a screen recording running alongside one already has the pill, the
    /// menu-bar glyph and its own popover row saying so.
    private var headerSubtitle: String {
        if controller.isRecording { return "Recording in progress" }
        if controller.isProcessing { return "Transcribing in the background" }
        return "Local-first meeting recorder"
    }

    /// The subtitle as a view, so a lone screen recording can tick live digits
    /// ("Recording the screen · 02:14"). `TimelineView(.periodic)` only exists
    /// on that branch — the resting popover must not schedule a 1 Hz redraw.
    @ViewBuilder
    private var headerSubtitleView: some View {
        if screenRecordingOwnsSubtitle, let since = screenRecording.since {
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text("Recording the screen · \(elapsed(since: since, now: context.date))")
                    .monospacedDigit()
            }
        } else if screenRecordingOwnsSubtitle {
            // Active but with no fixed start yet (checking permission, picking
            // a region, finalizing) — say so without inventing digits.
            Text("Recording the screen")
        } else {
            Text(headerSubtitle)
        }
    }

    /// True only when there is no meeting state to report and a screen
    /// recording is in flight.
    private var screenRecordingOwnsSubtitle: Bool {
        !controller.isRecording && !controller.isProcessing && screenRecording.isActive
    }

    /// Wall-clock elapsed digits for a session that started at `since`.
    private func elapsed(since: Date, now: Date) -> String {
        ElapsedFormatter.string(seconds: Int(now.timeIntervalSince(since)))
    }

    // MARK: - Record control

    /// The hero record button (the single glass element) and the transient
    /// status / model-download lines, grouped on one card so the popover's
    /// primary action reads as a distinct block. Deliberately money-free —
    /// provider usage lives in Settings → Usage, nowhere else.
    @ViewBuilder
    private var recordControl: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Button {
                Task {
                    if controller.isRecording {
                        await controller.stop()
                    } else {
                        await controller.start()
                    }
                }
            } label: {
                Label(
                    controller.isRecording ? "Stop Recording" : "Start Recording",
                    systemImage: controller.isRecording ? "stop.fill" : "record.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .kleothProminentButton()
            .tint(controller.isRecording ? KleothPalette.recordingTint : .accentColor)
            .controlSize(.large)
            // Never locked by processing: transcription runs in the background
            // (the in-flight meeting spins in the list below) and the next
            // recording can start immediately.
            .disabled(!controller.consentAcknowledged)

            statusLine

            if let progress = controller.modelDownloadProgress {
                modelDownloadLine(progress)
            }
        }
        .kleothCard(padding: KleothMetrics.spacingM)
    }

    // MARK: - Screen recording

    /// The universal entry point for screen recording (§2.2): one row that
    /// starts, then becomes the stop control with live digits, then a quiet
    /// pointer to the file that was just written.
    ///
    /// This is the entry for a user who has dictation switched off — the pill
    /// appears anyway once a recording is in flight (§6.3), but it is not
    /// something they would think to look for.
    @ViewBuilder
    private var screenRecordingSection: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            screenRecordingRow

            if let summary = screenRecording.lastSummary {
                lastScreenRecordingRow(summary)
            }
        }
    }

    /// Start / stop / finalizing — the `dictationAccessNotice` look: a plain
    /// caption-sized label row, not a second hero button (the meeting record
    /// button is the popover's single glass element and stays that way).
    @ViewBuilder
    private var screenRecordingRow: some View {
        if screenRecording.machineState == .saving {
            Label("Saving screen recording…", systemImage: "square.and.arrow.down")
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary)
        } else if screenRecording.isActive {
            Button { screenRecording.stop() } label: {
                Group {
                    if let since = screenRecording.since {
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            Label(
                                "Stop screen recording · \(elapsed(since: since, now: context.date))",
                                systemImage: "stop.fill"
                            )
                            .monospacedDigit()
                        }
                    } else {
                        Label("Stop screen recording", systemImage: "stop.fill")
                    }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.kleothRow)
            .foregroundStyle(KleothPalette.recordingTint)
            .help("Stop the screen recording and save it to ~/Kleoth/screen-recordings")
        } else {
            Button { screenRecording.start(from: .popover) } label: {
                Label("Record screen…", systemImage: "record.circle")
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.kleothRow)
            .foregroundStyle(.secondary)
            .help("Record the screen with system audio and your microphone. Pick a display or drag a region; macOS may ask for Screen Recording access the first time.")
        }
    }

    /// "Last screen recording · 02:14 · 48 MB", with the way to reach the file
    /// (§2.5b). Kept in the popover rather than History — v1 has no Recordings
    /// scope, and the file is a plain .mp4 the user owns.
    private func lastScreenRecordingRow(_ summary: ScreenRecordingSummary) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            HStack(spacing: KleothMetrics.spacingS) {
                Text("Last screen recording · \(summary.pillText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: KleothMetrics.spacingS)

                Button("Open") { openRecordings(select: summary.url) }
                    .help("Watch this recording with its transcript in the History window")
                Button("Reveal") { screenRecording.revealLast() }
                    .help("Show the recording in Finder")
                Button(copiedLastPath ? "Copied!" : "Copy Path") { copyLastPath() }
                    .help("Copy the recording's file path")
            }
            .buttonStyle(.link)
            .font(.caption)

            // "Stopped: display disconnected" / "mic dropped for 1.2 s at 3:12"
            // — the honest tail of a session that did not end plainly.
            if let detail = screenRecording.lastStopDetail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func copyLastPath() {
        screenRecording.copyLastPath()
        copiedResetTask?.cancel()
        copiedLastPath = true
        copiedResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedLastPath = false
        }
    }

    // MARK: - Status

    /// Transient status text (saves, errors, brief "Finalizing…"). Background
    /// transcription progress is NOT surfaced here — the in-flight meeting's
    /// list row carries its own spinner — so this hides whenever the message is
    /// just the resting "Idle".
    @ViewBuilder
    private var statusLine: some View {
        if !isIdleStatus {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                HStack(spacing: KleothMetrics.spacingS) {
                    // Indeterminate spinner only when there's no determinate
                    // upload progress to show (the bar below covers uploading).
                    if controller.isProcessing && controller.transcriptionProgress == nil {
                        ProgressView().controlSize(.small)
                    }
                    Text(controller.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                if let progress = controller.transcriptionProgress {
                    ProgressView(value: progress)
                        .controlSize(.small)
                }
            }
        }
    }

    /// Whether the status message is just the resting "Idle" placeholder, so we
    /// can suppress an otherwise-empty status row.
    private var isIdleStatus: Bool {
        controller.statusMessage.trimmingCharacters(in: .whitespaces).lowercased() == "idle"
    }

    /// First-run / background model download progress — a determinate bar plus a
    /// quiet percentage caption.
    private func modelDownloadLine(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            ProgressView(value: progress)
                .controlSize(.small)
            Text("Downloading transcription model… \(Int(progress * 100))%")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Dictation

    /// Dictation is on but the hotkey can't be installed: one actionable line.
    /// Only ever shown in the enabled-but-untrusted state (design §7).
    private var dictationAccessNotice: some View {
        Button { dictation.requestAccessibility() } label: {
            Label("Dictation needs Accessibility access", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.kleothRow)
        .foregroundStyle(KleothPalette.pendingTint)
        .help("Grant Kleoth Accessibility access so the fn+shift dictation hotkey and paste can work")
    }

    /// The pill menu's "Hide for 1 hour" is in effect. The pill itself is
    /// gone, so this is the one place to bring it back early.
    private func pillHiddenNotice(until: Date) -> some View {
        Button { dictation.showPillNow() } label: {
            Label(
                "Pill hidden until \(until.formatted(date: .omitted, time: .shortened)) · Show now",
                systemImage: "eye.slash"
            )
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.kleothRow)
        .foregroundStyle(.secondary)
        .help("Dictation still works while the pill is hidden. Click to show the pill again now.")
    }

    // MARK: - Updates

    /// A scheduled check found a newer Kleoth and the popover shows it (Sparkle's gentle reminder
    /// for a menu-bar app). Update brings Sparkle's alert forward: release notes, then Install.
    private func updateAvailableNotice(_ update: UpdaterController.PendingUpdate) -> some View {
        HStack(spacing: KleothMetrics.spacingM) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("New version of Kleoth is available")
                    .font(.callout.weight(.medium))
                Text("Kleoth \(update.version) · you have \(updates.currentVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: KleothMetrics.spacingS)
            Button("Update") { updates.checkForUpdates() }
                .controlSize(.small)
                .disabled(!updates.canCheckNow)
                .help("See what's new in Kleoth \(update.version) and install it")
        }
        .kleothCard(padding: KleothMetrics.spacingM)
    }

    /// The user chose Install and Relaunch while something was in flight: it waits.
    private func updateWaitingNotice(_ update: UpdaterController.PendingUpdate) -> some View {
        Label {
            Text("Kleoth \(update.version) installs after \(update.waitingFor ?? "the current job"), then reopens.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Installing quits and reopens Kleoth, so it waits until nothing is recording, transcribing or dictating.")
    }

    /// The running version and the way to ask for a newer one, quiet above the footer.
    private var versionRow: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Text("Kleoth \(updates.currentVersion)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer(minLength: KleothMetrics.spacingS)
            if updates.isEnabled {
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .buttonStyle(.link)
                    .disabled(!updates.canCheckNow)
                    .help("Ask whether a newer Kleoth is out")
            }
        }
        .font(.caption)
        .padding(.horizontal, KleothMetrics.spacingXS)
    }

    // MARK: - Recent meetings (quick links into the History window)

    @ViewBuilder
    private var recentSection: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            KleothSectionHeader("Recent meetings", systemImage: "clock.arrow.circlepath")

            if controller.recentMeetings.isEmpty {
                Text("No meetings yet. Record a call, or run `kleoth transcribe` — they show up here automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .kleothCard(padding: KleothMetrics.spacingM)
            } else {
                VStack(spacing: 0) {
                    let shown = Array(controller.recentMeetings.prefix(recentLimit))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, meeting in
                        Button { openHistory(select: meeting.id) } label: {
                            RecentMeetingRow(
                                meeting: meeting,
                                isSummarizing: controller.isSummarizingMeeting(meeting.directory)
                            )
                        }
                        .buttonStyle(.kleothRow)

                        if index < shown.count - 1 {
                            Divider().padding(.leading, KleothMetrics.spacingM)
                        }
                    }
                }
                .kleothCard(padding: KleothMetrics.spacingXS)

                if controller.recentMeetings.count > recentLimit {
                    Button("Show all \(controller.recentMeetings.count) meetings…") {
                        openHistory(select: nil)
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                    .padding(.leading, KleothMetrics.spacingXS)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: KleothMetrics.spacingM) {
            Button {
                openHistory(select: nil)
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .help("Open the History window to browse all meetings")

            Spacer(minLength: 0)

            Button {
                // LSUIElement agents must activate before opening a window/panel.
                NSApplication.shared.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
            }
            .help("Open Settings")

            Button {
                // Quitting kills any background transcription with it — warn
                // first so a freshly-stopped meeting isn't silently abandoned
                // (the audio stays on disk and resurfaces as "Untranscribed").
                // A meeting or a screen recording in flight is the same kind
                // of surprise: `applicationShouldTerminate` does stop and save
                // what was captured (screen recording §2.7; a meeting's lanes
                // and meta.json at once, the rest at the next launch —
                // unfinished-meetings design), but the user should choose
                // that, not discover it.
                if controller.isProcessing || controller.isRecording || screenRecording.isActive {
                    confirmQuit = true
                } else {
                    NSApplication.shared.terminate(nil)
                }
            } label: {
                Label("Quit", systemImage: "power")
            }
            .help("Quit Kleoth")
        }
        .font(.callout)
        .buttonStyle(.kleothRow)
        .foregroundStyle(.secondary)
        .confirmationDialog(
            quitDialogTitle,
            isPresented: $confirmQuit,
            titleVisibility: .visible
        ) {
            Button("Quit Anyway", role: .destructive) { NSApplication.shared.terminate(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(quitDialogMessage)
        }
    }

    /// The quit guard covers three in-flight jobs. A capture leads (a screen
    /// recording first: it is the one the user is actively looking at), then
    /// a transcription.
    private var quitDialogTitle: String {
        if screenRecording.isActive { return "A screen recording is in progress." }
        if controller.isRecording { return "A meeting is being recorded." }
        if controller.isSavingMeeting { return "A meeting is being saved." }
        return "A meeting is still transcribing."
    }

    private var quitDialogMessage: String {
        var parts: [String] = []
        if screenRecording.isActive { parts.append("Quit saves what was recorded so far.") }
        if controller.isRecording {
            // `beginTerminationStop`: saved now, transcribed at the next launch
            // only with auto-transcribe on (`recoverUnfinishedMeetings`).
            parts.append(screenRecording.isActive
                ? "The meeting being recorded stops and is saved too."
                : "Quit stops the meeting and saves what was recorded so far.")
        }
        if controller.isSavingMeeting {
            // `beginTerminationStop` waits for a stop in flight within its budget;
            // what it doesn't finish, the next launch does.
            parts.append(controller.isRecording
                ? "A meeting stopped a moment ago is still being saved: Quit waits a few seconds for it."
                : "Quit waits a few seconds for it to be saved. Anything left is finished the next time Kleoth opens.")
        }
        if controller.isRecording || controller.isSavingMeeting {
            parts.append(controller.settings.autoTranscribe
                ? "It is transcribed the next time Kleoth opens."
                : "You can transcribe it later from the list.")
        }
        if controller.isProcessingBeyondSaving {
            parts.append(parts.isEmpty
                ? "Quitting stops the processing. The audio stays saved — you can transcribe it later from the list."
                : "A meeting is still transcribing, and quitting stops that — its audio stays saved.")
        }
        return parts.joined(separator: " ")
    }

    /// Opens History on the **Recordings** scope with `url` selected — the
    /// `openHistory(select:)` idiom for the other list. The id a recording is
    /// keyed by is its standardized path (`ScreenRecordingItem.id`).
    private func openRecordings(select url: URL?) {
        screenRecording.selectedRecordingID = url?.standardizedFileURL.path
        HistoryRouting.requestedScope = .recordings
        screenRecording.recordingsHistoryRequest += 1
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "kleoth-history")
    }

    /// Opens History on the Meetings scope. The popover's entry points are all
    /// about meetings (a recent row, "Show all N meetings…", the footer button
    /// whose help text says "browse all meetings"), so an already-open window
    /// left on Dictations is switched back — otherwise a row click would
    /// silently land on the dictation list.
    private func openHistory(select id: RecentMeeting.ID?) {
        controller.selectedMeetingID = id
        HistoryRouting.requestedScope = .meetings
        controller.meetingsHistoryRequest += 1
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "kleoth-history")
    }
}

// MARK: - Recent meeting row

/// One tappable row in the popover's recent list: a speaker-style status dot, the
/// title, a secondary time · duration line, and a trailing tier badge (or an
/// "Untranscribed" chip). Highlights on hover so it reads as actionable, and
/// matches the History sidebar's badge language. No costs here — provider usage
/// lives in Settings → Usage only.
private struct RecentMeetingRow: View {
    let meeting: RecentMeeting
    /// Whether the in-flight run is a summary alone (Summarize), so the busy
    /// label says "Summarizing…" rather than "Transcribing…".
    let isSummarizing: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: KleothMetrics.spacingM) {
            // A small status dot: accent for processed meetings, orange for
            // audio-only folders still awaiting transcription.
            Circle()
                .fill(meeting.isProcessed ? Color.accentColor : KleothPalette.pendingTint)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title)
                    .font(.callout)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: KleothMetrics.spacingS)

            trailing
        }
        .padding(.vertical, KleothMetrics.spacingS)
        .padding(.horizontal, KleothMetrics.spacingS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: KleothMetrics.cornerRadiusChip, style: .continuous)
                .fill(Color.primary.opacity(isHovering ? 0.06 : 0))
        )
        .onHover { isHovering = $0 }
    }

    /// "5:26 PM · 12m 03s" — falls back to the day when no clock time is known.
    private var subtitle: String {
        var parts: [String] = []
        if let time = MeetingFormat.time(meeting) {
            parts.append(time)
        } else {
            parts.append(meeting.date)
        }
        if let duration = MeetingFormat.duration(meeting.durationSecs) {
            parts.append(duration)
        }
        return parts.joined(separator: " · ")
    }

    /// Trailing accessory: a live spinner while the meeting is queued/being
    /// transcribed or summarized in the background, a "Cloud" badge for
    /// cloud-transcribed meetings, or an "Untranscribed" chip for audio-only
    /// folders. On-device rows stay quiet — that's the default, so it needs no
    /// badge in this compact list.
    @ViewBuilder
    private var trailing: some View {
        if meeting.isTranscribing {
            HStack(spacing: KleothMetrics.spacingXS) {
                ProgressView()
                    .controlSize(.mini)
                Text(isSummarizing ? "Summarizing…" : "Transcribing…")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } else if !meeting.isProcessed {
            KleothPill("Untranscribed", tint: KleothPalette.pendingTint)
        } else if TranscriptTier.isSOTA(meeting.transcriptTier) {
            KleothTierBadge(isSOTA: true)
        }
    }
}

// MARK: - Recording indicator

/// A small animated red dot + "Recording" label. The pulse respects Reduce
/// Motion: when motion is reduced it stays a steady, fully-opaque dot.
private struct RecordingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: KleothMetrics.spacingXS) {
            Circle()
                .fill(KleothPalette.recordingTint)
                .frame(width: 8, height: 8)
                .opacity(reduceMotion ? 1.0 : (pulsing ? 0.3 : 1.0))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                    value: pulsing
                )
            Text("Recording")
                .font(.caption2.weight(.medium))
                .foregroundStyle(KleothPalette.recordingTint)
        }
        .onAppear { pulsing = true }
    }
}
