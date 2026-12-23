import SwiftUI
import AppKit
import KleothCore

/// The scope the latest History request asked for, read by a History window
/// as it MOUNTS. The request counters (`meetingsHistoryRequest`, …) only reach
/// a window that is already open — `onChange` never fires for the value a view
/// mounts with — so a request that opens the window (the pill's "Dictation
/// history…", Settings' History rows, the popover's recording row) landed on
/// Meetings whatever it asked for. Every request site sets this; the window
/// consumes it on appear, and an open window clears it as it flips.
@MainActor
enum HistoryRouting {
    static var requestedScope: HistoryScope?
}

/// What a meeting's page asks over the window. History shows it, never the
/// page: macOS 26 crashes when the view that opened a sheet goes away while
/// the sheet is still coming down, and choosing another meeting does that.
@MainActor
final class MeetingDialogs: ObservableObject {
    static let shared = MeetingDialogs()

    struct SpeakerNames: Identifiable {
        let id = UUID()
        let directory: URL
        let transcript: Transcript
        let speakerId: String?
    }

    @Published var speakerNames: SpeakerNames?
    /// The meetings Remove Transcription asks about. Nil = no dialog.
    @Published var removal: [RecentMeeting]?

    private init() {}

    func renameSpeakers(of transcript: Transcript, in directory: URL, startingWith speakerId: String?) {
        guard speakerNames == nil else { return }
        speakerNames = SpeakerNames(directory: directory, transcript: transcript, speakerId: speakerId)
    }

    func windowClosed() {
        speakerNames = nil
        removal = nil
    }
}

/// Which history the window is showing. Meetings and dictations are different
/// enough — a Finder-like folder list vs. a text-only log — that each gets its
/// own `NavigationSplitView` behind a scope picker, rather than one list over a
/// union ID type threaded through the meetings sidebar.
enum HistoryScope: String, CaseIterable, Identifiable {
    case meetings, dictations, recordings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .meetings: return "Meetings"
        case .dictations: return "Dictations"
        // "Screen recordings" does not fit beside the other two in a 260 pt sidebar.
        case .recordings: return "Screen"
        }
    }

    var accessibilityLabel: String { self == .recordings ? "Screen recordings" : label }
}

/// The scope switch. It lives in the sidebar's top safe area — not the window
/// toolbar, where it would read as a window-level mode switch rather than a
/// filter over the list beneath it.
struct HistoryScopePicker: View {
    @Binding var scope: HistoryScope

    var body: some View {
        Picker("", selection: $scope) {
            ForEach(HistoryScope.allCases) { scope in
                Text(scope.label).accessibilityLabel(scope.accessibilityLabel).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, KleothMetrics.spacingS)
        .padding(.vertical, KleothMetrics.spacingS)
    }
}

/// What stands above every History list: the picker, and why the last
/// recording did not start, until the next one is tried. No background of its
/// own (`kleothSidebarHeader`).
struct HistorySidebarHeader: View {
    @Binding private var scope: HistoryScope
    private let startFailure: String?

    init(scope: Binding<HistoryScope>, startFailure: String?) {
        _scope = scope
        self.startFailure = startFailure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let startFailure {
                StartFailureLine(startFailure)
                    .padding(.horizontal, KleothMetrics.spacingM)
                    .padding(.top, KleothMetrics.spacingS)
            }
            HistoryScopePicker(scope: $scope)
        }
    }
}

/// Why a recording did not start, whole.
struct StartFailureLine: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        KleothStatusLabel(text, systemImage: "exclamationmark.triangle.fill", tone: .failure)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Resizable window for browsing ALL meetings: a searchable, day-grouped
/// sidebar plus a detail pane. This is the "full scale" history; the menu-bar
/// popover stays a control surface. A segmented picker above the sidebar swaps
/// it for the dictation log (`DictationsListView`).
///
/// The meetings sidebar behaves like Finder: ⌘-click / ⇧-click multi-select, ⌫
/// (or the context menu) moves the selection to the Trash with no confirmation
/// (it's recoverable — per the HIG, undoable actions don't get alerts), and
/// double-click renames the meeting inline.
struct HistoryView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var covers: CoverController
    @EnvironmentObject private var afterMeeting: AfterMeetingController
    @ObservedObject private var dialogs = MeetingDialogs.shared
    @State private var scope: HistoryScope = .meetings
    @State private var selection = Set<RecentMeeting.ID>()
    @State private var search = ""
    /// The words of `search` found in summaries and transcripts
    /// (`HistoryFullTextSearch`); nil until the first answer for the query.
    @State private var fullText: HistoryFullTextSearch.Results?
    @State private var isSearchingFullText = false

    // Inline rename (Finder-style): which row is editing, and the draft title.
    @State private var renamingID: RecentMeeting.ID?
    @State private var renameDraft = ""
    @FocusState private var renameFocus: RecentMeeting.ID?

    /// A context-menu cover batch waiting on its confirmation: OpenRouter bills
    /// each cover, so five or more ask first (§3.5). Nil = no dialog.
    @State private var pendingBatch: [RecentMeeting]?

    var body: some View {
        // The window-lifetime hooks live HERE, above the scope switch — not on
        // the meetings split view. Attached to a branch they would tear that
        // branch down on every scope flip: `windowClosed()` (a needless
        // activation-policy flip) plus a re-run of the meetings reload on the way
        // back. Up here they fire once per window, as intended.
        Group {
            switch scope {
            case .meetings: meetingsScope
            case .dictations: DictationsListView(scope: $scope)
            case .recordings: RecordingsListView(scope: $scope)
            }
        }
        .task {
            controller.loadRecentMeetings()
            if selection.isEmpty,
               let initial = controller.selectedMeetingID ?? controller.recentMeetings.first?.id {
                selection = [initial]
            }
        }
        // Become a regular, ⌘-Tab-able app while this window is open, then revert
        // to a pure menu-bar agent when it closes. Without this, an LSUIElement
        // (.accessory) app's windows don't show in the ⌘-Tab switcher.
        .onAppear {
            AppActivation.shared.windowOpened()
            if let requested = HistoryRouting.requestedScope { scope = requested }
            HistoryRouting.requestedScope = nil
        }
        .onDisappear {
            AppActivation.shared.windowClosed()
            dialogs.windowClosed()
        }
        .sheet(item: $dialogs.speakerNames) { names in
            SpeakerRenameView(meetingDir: names.directory, transcript: names.transcript, speakerId: names.speakerId)
                .environmentObject(controller)
        }
        // Not on the list: the covers dialog is there, and one of two on the
        // same view never opens.
        .confirmationDialog(
            SettingsText.removeTranscripts(dialogs.removal?.count ?? 1),
            isPresented: Binding(get: { dialogs.removal != nil }, set: { if !$0 { dialogs.removal = nil } }),
            titleVisibility: .visible,
            presenting: dialogs.removal
        ) { meetings in
            Button("Remove", role: .destructive) { controller.removeTranscriptions(meetings) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(SettingsText.removeGoesToTrash)
        }
        // The popover's deep links live up here too, NOT on the meetings
        // branch: that branch isn't mounted while the scope is Dictations, so
        // a row click in the popover would bring the window forward still
        // showing dictations and select nothing. Both observers force the
        // scope; the request counter also covers "Show all meetings…" (no id)
        // and a repeat click on the already-selected meeting (no id change).
        .onChange(of: controller.meetingsHistoryRequest) { _, _ in
            HistoryRouting.requestedScope = nil
            scope = .meetings
            if let id = controller.selectedMeetingID { selection = [id] }
        }
        .onChange(of: controller.selectedMeetingID) { _, newValue in
            guard let newValue else { return }
            scope = .meetings
            selection = [newValue]
        }
        // The popover's "Last screen recording" row, same idiom: the counter
        // flips the scope (a repeat click on the already-selected recording
        // changes no id), and `RecordingsListView` observes the id itself.
        .onChange(of: screenRecording.recordingsHistoryRequest) { _, _ in
            HistoryRouting.requestedScope = nil
            scope = .recordings
        }
        // The pill menu's "Dictation history…", same idiom.
        .onChange(of: dictation.dictationsHistoryRequest) { _, _ in
            HistoryRouting.requestedScope = nil
            scope = .dictations
        }
    }

    /// The meetings scope, unchanged. Its two remaining `.onChange` handlers
    /// stay here: they maintain meetings-only state (selection validity, the
    /// rename field), and neither fires on mount, so a scope flip costs nothing.
    private var meetingsScope: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        // Full-text search, a beat after typing stops, off the main actor.
        .task(id: search) { await searchFullText(search) }
        .task { HistoryFullTextSearch.warm(root: controller.settings.outputDir) }
        .onChange(of: controller.recentMeetings) { _, meetings in
            // Keep selection valid as the list reloads (e.g. after a delete or a
            // background scan): drop vanished ids, fall back to the newest meeting.
            let valid = Set(meetings.map(\.id))
            selection = selection.intersection(valid)
            if selection.isEmpty, let first = meetings.first?.id {
                selection = [first]
            }
            // A row that disappeared mid-edit can't keep its rename field.
            if let renaming = renamingID, !valid.contains(renaming) {
                cancelRename()
            }
        }
        .onChange(of: renameFocus) { _, newValue in
            // Click-away commits, Finder-style. Cancel (Esc) clears `renamingID`
            // BEFORE focus resigns, so this observer sees nil and does nothing.
            if let renaming = renamingID, newValue != renaming {
                commitRename()
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(groups, id: \.label) { group in
                Section(group.label) {
                    ForEach(group.meetings) { meeting in
                        MeetingSidebarRow(
                            meeting: meeting,
                            condition: controller.condition(of: meeting),
                            showsCover: covers.showsCovers,
                            isDrawingCover: covers.isBusy(meeting.directory),
                            failedActions: afterMeeting.failedActions(at: meeting.directory),
                            searchHit: searchHit(for: meeting),
                            isRenaming: renamingID == meeting.id,
                            renameDraft: $renameDraft,
                            renameFocus: $renameFocus,
                            onCommit: commitRename,
                            onCancel: cancelRename
                        )
                        .tag(meeting.id)
                        .listRowInsets(EdgeInsets(
                            top: KleothMetrics.spacingXS,
                            leading: KleothMetrics.spacingS,
                            bottom: KleothMetrics.spacingXS,
                            trailing: KleothMetrics.spacingS
                        ))
                    }
                }
            }
        }
        // Right-click menu + double-click, attached to the List (the selection
        // container). The closure's set reflects what was actually clicked — the
        // full selection, or just the row under the pointer when it sits outside
        // the selection — so never read `selection` in here.
        .contextMenu(forSelectionType: RecentMeeting.ID.self) { ids in
            contextMenuItems(for: ids)
        } primaryAction: { ids in
            // Double-click (and Return) on a single row → inline rename, like Finder.
            guard ids.count == 1, let id = ids.first, let meeting = meeting(for: id) else { return }
            beginRename(meeting)
        }
        // The context menu's cover batch with OpenRouter and N ≥ 5. It names
        // no amount: money appears only in Settings → Usage. `presenting:`
        // hands the batch to the buttons as it was when the dialog opened, so
        // the dismissal clearing `pendingBatch` can't race the Draw action.
        .confirmationDialog(
            "Draw \(pendingBatch?.count ?? 0) covers with OpenRouter?",
            isPresented: Binding(get: { pendingBatch != nil }, set: { if !$0 { pendingBatch = nil } }),
            titleVisibility: .visible,
            presenting: pendingBatch
        ) { batch in
            Button("Draw Covers") { covers.draw(batch) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Each one is billed to your OpenRouter account.")
        }
        // ⌫ moves the current selection to the Trash (needs List keyboard focus).
        .onDeleteCommand { deleteMeetings(with: selection) }
        .searchable(text: $search, placement: .sidebar, prompt: "Search meetings")
        .navigationTitle("Meetings")
        .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        .overlay {
            if controller.recentMeetings.isEmpty {
                ContentUnavailableCompat(
                    title: SettingsText.noMeetings,
                    systemImage: "waveform",
                    message: "Record a call from the menu bar.",
                    illustration: .noMeetings
                )
            } else if filtered.isEmpty, isSearchingFullText {
                ProgressView("Searching transcripts…")
                    .controlSize(.small)
            } else if filtered.isEmpty {
                ContentUnavailableCompat(
                    title: "No matches",
                    systemImage: "magnifyingglass",
                    message: "No meeting title, summary or transcript has “\(search)”."
                )
            }
        }
        .kleothSidebarHeader { HistorySidebarHeader(scope: $scope, startFailure: controller.startFailure) }
    }

    /// Context-menu body for a right-clicked set of rows. Rename only offers
    /// itself for a single meeting with a `meta.json` to hold the title: every
    /// meeting gets one when it stops, transcribed or not. A folder recorded
    /// before 0.5.1, or one whose finalize or `meta.json` write failed, has none.
    @ViewBuilder
    private func contextMenuItems(for ids: Set<RecentMeeting.ID>) -> some View {
        if !ids.isEmpty {
            if ids.count == 1, let id = ids.first, let meeting = meeting(for: id),
               meeting.hasMetadata, !meeting.isTranscribing {
                Button("Rename") { beginRename(meeting) }
            }
            Button("Show in Finder") {
                let urls = ids.compactMap { meeting(for: $0)?.directory }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
            // Covers for the clicked meetings that can take one: summarized,
            // no picture yet, not mid-run. One already being drawn is left
            // out, because the controller would skip it, so N counts only the
            // covers this click starts (and the confirmation bills for).
            let drawable = ids.compactMap { meeting(for: $0) }.filter {
                $0.hasSummary && $0.coverImageURL == nil && !$0.isTranscribing && !covers.isBusy($0.directory)
            }
            // An action, so it needs an engine: a demo launch shows covers
            // (`showsCovers`) but draws none, and must offer no dead item.
            if covers.engine != nil, !drawable.isEmpty {
                Button(drawable.count == 1 ? "Draw Cover" : "Draw Covers for \(drawable.count) Meetings") {
                    requestCovers(drawable)
                }
            }
            // Revert to audio-only (artifacts go to the Trash; title/audio stay).
            // `ids` is authoritative here — never read `selection` in this closure.
            let revertible = ids.compactMap { meeting(for: $0) }
                .filter { $0.isProcessed && !$0.isTranscribing }
            if !revertible.isEmpty {
                Button("Remove Transcription…") { dialogs.removal = revertible }
            }
            Divider()
            Button(role: .destructive) {
                deleteMeetings(with: ids)
            } label: {
                Label(
                    ids.count > 1 ? "Move \(ids.count) to Trash" : "Move to Trash",
                    systemImage: "trash"
                )
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        let selected = controller.recentMeetings.filter { selection.contains($0.id) }
        if selected.count > 1 {
            multiSelectionState(selected)
        } else if let meeting = selected.first {
            MeetingDetailView(meeting: meeting)
                .id(meeting.id) // rebuild (and reload) when the selection changes
        } else {
            ContentUnavailableCompat(
                title: "Select a meeting",
                systemImage: "doc.text",
                message: "Choose a meeting from the list to read its transcript and summary.",
                illustration: .selectMeeting
            )
        }
    }

    /// "N selected" placeholder with the bulk action, shown while ⌘-selecting
    /// several rows (Mail/Finder norm for a multi-selection detail pane).
    private func multiSelectionState(_ meetings: [RecentMeeting]) -> some View {
        VStack(spacing: KleothMetrics.spacingM) {
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("\(meetings.count) meetings selected")
                .font(.headline)
            Text(multiSelectionSubtitle(meetings))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(role: .destructive) {
                controller.deleteMeetings(meetings)
            } label: {
                Label("Move \(meetings.count) to Trash", systemImage: "trash")
            }
            .padding(.top, KleothMetrics.spacingS)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    /// "Combined length: 42m 10s · 214 MB on disk." when durations/sizes are
    /// known, plus the recoverability note for the bulk delete. Sizes resolve in
    /// the background, so the disk total covers whichever rows have one so far.
    private func multiSelectionSubtitle(_ meetings: [RecentMeeting]) -> String {
        let total = meetings.compactMap(\.durationSecs).reduce(0, +)
        let bytes = meetings.compactMap(\.sizeBytes).reduce(0, +)
        let recoverable = "Deleting moves the meeting folders to the Trash."
        var parts: [String] = []
        if total > 0, let formatted = MeetingFormat.duration(total) {
            parts.append("Combined length: \(formatted)")
        }
        if let size = MeetingFormat.fileSize(bytes) {
            parts.append("\(size) on disk")
        }
        guard !parts.isEmpty else { return recoverable }
        return "\(parts.joined(separator: " · ")). \(recoverable)"
    }

    // MARK: - Actions

    private func meeting(for id: RecentMeeting.ID) -> RecentMeeting? {
        controller.recentMeetings.first { $0.id == id }
    }

    private func deleteMeetings(with ids: Set<RecentMeeting.ID>) {
        let meetings = controller.recentMeetings.filter { ids.contains($0.id) }
        guard !meetings.isEmpty else { return }
        controller.deleteMeetings(meetings)
        // onChange(of: recentMeetings) re-points the selection at the newest row.
    }

    /// Draw Cover(s) from the context menu, in the Style setting. OpenRouter
    /// bills per cover, so five or more there ask first. The local server and
    /// Codex cost Kleoth nothing and go straight to the queue.
    private func requestCovers(_ meetings: [RecentMeeting]) {
        if covers.engine == .openRouter, meetings.count >= 5 {
            pendingBatch = meetings
        } else {
            covers.draw(meetings)
        }
    }

    // MARK: - Inline rename

    private func beginRename(_ meeting: RecentMeeting) {
        // In-flight rows and folders without a meta.json (still finalizing, or
        // recorded before 0.5.1 wrote it at stop) can't hold a title yet; an
        // untranscribed or reverted meeting has its meta and renames.
        guard meeting.hasMetadata, !meeting.isTranscribing else { return }
        renameDraft = meeting.title
        renamingID = meeting.id
        selection = [meeting.id]
        // Defer focus one runloop tick so the TextField exists before it's asked
        // to become first responder (it then select-alls its text, like Finder).
        DispatchQueue.main.async { renameFocus = meeting.id }
    }

    private func commitRename() {
        guard let id = renamingID else { return }
        let draft = renameDraft
        endRename() // clears focus first so the focus observer can't double-commit
        if let meeting = meeting(for: id) {
            controller.renameMeeting(meeting, to: draft) // trims; ignores empty/unchanged
        }
    }

    private func cancelRename() {
        endRename()
    }

    private func endRename() {
        renamingID = nil
        renameFocus = nil
        renameDraft = ""
    }

    // MARK: - Filtering / grouping

    /// Title or date containing the text (at once), plus every meeting whose
    /// title, people, summary or transcript has all its words in any form
    /// (`HistoryFullTextSearch`, when its answer lands). Day order is kept.
    private var filtered: [RecentMeeting] {
        guard !search.isEmpty else { return controller.recentMeetings }
        let query = search.lowercased()
        let hits = currentHits
        return controller.recentMeetings.filter {
            $0.title.lowercased().contains(query) || $0.date.contains(query)
                || hits[$0.directory.lastPathComponent] != nil
        }
    }

    /// The full-text answer for what the field holds now (none for an older query).
    private var currentHits: [String: MeetingSearchHit] {
        guard let fullText, fullText.query == search else { return [:] }
        return fullText.hits
    }

    private func searchHit(for meeting: RecentMeeting) -> MeetingSearchHit? {
        search.isEmpty ? nil : currentHits[meeting.directory.lastPathComponent]
    }

    private func searchFullText(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            fullText = nil
            isSearchingFullText = false
            return
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        isSearchingFullText = true
        let results = await HistoryFullTextSearch.search(query, root: controller.settings.outputDir)
        guard let results, !Task.isCancelled, query == search else { return }
        fullText = results
        isSearchingFullText = false
    }

    /// Filtered meetings grouped into day sections, preserving the existing
    /// reverse-chronological order.
    private var groups: [(label: String, meetings: [RecentMeeting])] {
        var result: [(String, [RecentMeeting])] = []
        for meeting in filtered {
            let label = MeetingFormat.dayLabel(meeting)
            if let index = result.firstIndex(where: { $0.0 == label }) {
                result[index].1.append(meeting)
            } else {
                result.append((label, [meeting]))
            }
        }
        return result.map { (label: $0.0, meetings: $0.1) }
    }
}

/// One row in the history sidebar: a title with clear hierarchy over a secondary
/// "time · duration" line, its state (`MeetingStateLabel`) and a color-coded
/// tier badge. While renaming, the title swaps to an inline plain TextField (Enter
/// commits, Esc cancels — wiring lives in the parent). With Covers on, a 56 pt
/// cover tile sits at the trailing edge of a row that has a picture or a cover
/// being drawn. Built from the shared Kleoth design system so it reads as one
/// product with the rest of the app.
/// No costs here — provider usage lives in Settings → Usage only.
struct MeetingSidebarRow: View {
    let meeting: RecentMeeting
    /// What the row says about the meeting (`RecordingController.condition(of:)`).
    let condition: MeetingCondition
    /// Whether covers are shown (Covers ≠ Off, or a demo launch's own
    /// pictures: `CoverController.showsCovers`). Off shows no tile at all.
    let showsCover: Bool
    /// Whether a cover job is queued or running for this meeting: the row
    /// then shows the tile with its spinner even before there is a picture.
    let isDrawingCover: Bool
    /// After-meeting actions that FAILED here (design 2026-12-06 §9): a quiet
    /// mark, the names in its tooltip, the details on the meeting page.
    let failedActions: [AfterMeetingAction]
    /// Where the History search found its words in this meeting, if it did.
    let searchHit: MeetingSearchHit?
    let isRenaming: Bool
    @Binding var renameDraft: String
    var renameFocus: FocusState<RecentMeeting.ID?>.Binding
    let onCommit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        // The tile trails, so titles line up whether or not a row has art.
        HStack(alignment: .center, spacing: KleothMetrics.spacingS) {
            VStack(alignment: .leading, spacing: 3) {
                // Primary: the meeting title carries the row's weight.
                if isRenaming {
                    TextField("Meeting title", text: $renameDraft)
                        .textFieldStyle(.plain)
                        .font(.body.weight(.medium))
                        .focused(renameFocus, equals: meeting.id)
                        .onSubmit(onCommit)
                        .onExitCommand(perform: onCancel)
                } else {
                    Text(meeting.title)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.tail)
                }

                // Secondary: when it started and how long it ran.
                if let metadata = timeAndDuration {
                    Text(metadata)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // While searching: the words that matched, where and who said them.
                if let searchHit, searchHit.kind != .title {
                    HistorySearchSnippet(hit: searchHit)
                }

                // The state, then the transcription-tier badge (On-device / Cloud).
                // In a narrow list the words win over the badge: the page has it too.
                ViewThatFits(in: .horizontal) {
                    statusBadge(showsTier: true)
                    statusBadge(showsTier: condition.rowText == nil)
                }
                .padding(.top, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, KleothMetrics.spacingXS)

            // 56 pt — big enough to notice (the user's verdict on 40) — and
            // only where there is art or a job: at this size the neutral lyre
            // repeated down the list would be the loudest thing in the sidebar.
            if showsCover, meeting.coverImageURL != nil || isDrawingCover {
                MeetingCoverTile(meeting: meeting, size: 56)
            }
        }
    }

    /// "5:26 PM · 12m 03s · 214 MB", dropping whichever pieces are unknown.
    private var timeAndDuration: String? {
        let parts = [
            MeetingFormat.time(meeting),
            MeetingFormat.duration(meeting.durationSecs),
            MeetingFormat.fileSize(meeting.sizeBytes),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func statusBadge(showsTier: Bool) -> some View {
        HStack(spacing: KleothMetrics.spacingXS) {
            MeetingStateLabel(condition)
            if !condition.state.isWorking {
                if meeting.isProcessed, showsTier {
                    KleothTierBadge(isSOTA: TranscriptTier.isSOTA(meeting.transcriptTier))
                        .fixedSize()
                }
                if !failedActions.isEmpty {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(KleothPalette.failureTint)
                        .help("After this meeting, failed: \(failedActions.map(\.title).joined(separator: ", ")). Details on the meeting page.")
                        .accessibilityLabel("After-meeting action failed: \(failedActions.map(\.title).joined(separator: ", "))")
                }
            }
        }
    }
}
