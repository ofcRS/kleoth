import AppKit
import Combine
import KleothCore
import SwiftUI

/// What is typed into a page's title. Not the header's own state: a job that starts saves it first.
@MainActor final class MeetingTitleEditor: ObservableObject {
    /// Nil when the title isn't edited. It knows the title it replaces, so one the meeting got meanwhile isn't written over.
    @Published private(set) var typed: TypedTitle?
    /// Why it isn't saved.
    @Published private(set) var refusal: String?
    var draft: String? { typed?.text }

    private var meeting: RecentMeeting?
    private weak var controller: RecordingController?
    private var jobs: AnyCancellable?

    func begin(_ meeting: RecentMeeting, _ controller: RecordingController) {
        self.meeting = meeting
        self.controller = controller
        typed = controller.takeWaitingTitle(of: meeting) ?? TypedTitle(over: meeting.title)
        refusal = nil
        let dir = meeting.directory
        jobs = controller.jobs.sink { [weak self] job in
            MainActor.assumeIsolated {
                switch job {
                case .begins(let url) where url.standardizedFileURL == dir.standardizedFileURL:
                    self?.write()
                    self?.typed?.jobBegan(file: self?.controller?.storedTitle(in: dir))
                case .ended(let url) where url.standardizedFileURL == dir.standardizedFileURL:
                    self?.typed?.jobEnded(file: self?.controller?.storedTitle(in: dir))
                default: break
                }
            }
        }
    }

    /// A pasted line break would be a second line in every list.
    func type(_ text: String) {
        guard typed != nil else { return }
        typed?.type(text.replacing(/[\r\n]+/, with: " "))
        refusal = nil
    }

    /// Return: the user sees the title and wants it. A refused one stays in the field, with the reason under it.
    func save() {
        if let typed, typed.isChanged, let meeting, let controller {
            refusal = controller.renameMeeting(meeting, to: typed.text)
        }
        if refusal == nil { end() }
    }

    /// The field lost the keys.
    func lostKeys() {
        write()
        if refusal == nil { end() }
    }

    func end() {
        if typed != nil { typed = nil }
        if refusal != nil { refusal = nil }
        jobs = nil
    }

    /// Another meeting, or the window closed. A title that can't be saved now is kept, and tried again.
    func leave() {
        guard typed != nil, let meeting, let controller else { return }
        // In the Trash: nothing to rename, and the status line says where it went.
        if !MeetingStore.isGone(meeting.directory) {
            write()
            if let refusal, let typed { controller.keepTitle(typed, for: meeting, reason: refusal) }
        }
        end()
    }

    private func write() {
        guard let typed, typed.isChanged, let meeting, let controller else { return }
        refusal = controller.renameMeeting(meeting, to: typed)
        guard refusal == nil else { return }
        // Not used: the page says so.
        guard controller.unusedTitle(of: meeting) == nil else { return end() }
        self.typed?.saved()
        self.meeting?.title = typed.title
    }
}

/// The title, which a click makes editable, and the line of facts under it.
struct MeetingPageHeader: View {
    @EnvironmentObject private var controller: RecordingController

    private let meeting: RecentMeeting
    private let content: MeetingPageContent
    private let userNames: Set<String>
    @ObservedObject private var editor: MeetingTitleEditor
    private let scroll: MeetingPageScroll
    private let marks: PageMarks

    @State private var showsInfo = false
    @FocusState private var isFocused: Bool

    init(meeting: RecentMeeting, content: MeetingPageContent, editor: MeetingTitleEditor, scroll: MeetingPageScroll, marks: PageMarks, userNames: Set<String>) {
        self.meeting = meeting
        self.content = content
        self.userNames = userNames
        self.editor = editor
        self.scroll = scroll
        self.marks = marks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            title
                .background { MeetingPageMarker(part: .title, scroll: scroll) }
                // Before the cover, which stands above it.
                .accessibilitySortPriority(2)
            if let refusal = editor.refusal ?? (editor.draft == nil ? controller.waitingTitle(of: meeting)?.reason : nil) {
                Text(refusal)
                    .font(KleothFont.small)
                    .foregroundStyle(KleothPalette.failureText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if editor.draft == nil, let unused = controller.unusedTitle(of: meeting) {
                HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingXS) {
                    Text(MeetingText.titleNotUsed(unused))
                        .font(KleothFont.small)
                        .foregroundStyle(KleothPalette.failureText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { controller.dismissUnusedTitle(at: meeting.directory) } label: {
                        Image(systemName: "xmark").imageScale(.small).frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingXS) {
                Text(facts)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button { showsInfo = true } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("About this meeting")
                .accessibilityLabel("About this meeting")
                .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                    MeetingInfo(meeting: meeting, content: content)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Another meeting, or the window closed.
        .onDisappear(perform: editor.leave)
    }

    // MARK: - Title

    /// The list renames under the same conditions.
    private var canRename: Bool {
        meeting.hasMetadata && content.metadata != nil && !controller.isProcessingMeeting(meeting.directory)
    }

    @ViewBuilder
    private var title: some View {
        if editor.draft != nil {
            TextField("Title", text: Binding(get: { editor.draft ?? "" }, set: { editor.type($0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(KleothFont.pageTitle)
                .focused($isFocused)
                .onSubmit(editor.save)
                .onExitCommand(perform: editor.end)
                .onChange(of: isFocused) { _, isFocused in if !isFocused { editor.lostKeys() } }
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.quaternary.opacity(0.6))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -3)
                }
        } else if canRename {
            titleText
                .contentShape(Rectangle())
                .onTapGesture(perform: beginEditing)
                .onContinuousHover { phase in
                    if case .active = phase { NSCursor.iBeam.set() } else { NSCursor.arrow.set() }
                }
                .contextMenu {
                    Button("Rename…", action: beginEditing)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(shownTitle, forType: .string)
                    }
                }
                .accessibilityAction(named: "Rename", beginEditing)
        } else {
            titleText
                .textSelection(.enabled)
        }
    }

    private var titleText: some View {
        MarkedText(shownTitle, .title, marks)
            .font(KleothFont.pageTitle)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// Also one that isn't saved yet.
    private var shownTitle: String { controller.waitingTitle(of: meeting)?.title ?? meeting.title }

    private func beginEditing() {
        editor.begin(meeting, controller)
        // The field has to be there before it can take the focus, and then it
        // selects its text.
        DispatchQueue.main.async { isFocused = true }
    }

    // MARK: - Facts

    private var facts: String {
        MeetingPageFacts.line(
            day: MeetingFormat.dayLabel(meeting), time: MeetingFormat.time(meeting),
            seconds: meeting.durationSecs ?? content.metadata?.cost?.audioDurationSecs,
            people: MeetingPageFacts.people(content.metadata, speakerNames: content.speakerNames, userNames: userNames))
    }
}

/// What the info button shows. A row without a value isn't there.
struct MeetingInfo: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController

    let meeting: RecentMeeting
    let content: MeetingPageContent

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: KleothMetrics.spacingM, verticalSpacing: KleothMetrics.spacingS) {
            row("Transcript", tier.map(TranscriptTier.label))
            if content.hasTranscriptFile, content.versions.count > 1 {
                GridRow {
                    label("Version")
                    Picker("Version", selection: Binding(get: { tier ?? "" }, set: { controller.switchVariant(meeting, to: $0) })) {
                        ForEach(content.versions.sorted(), id: \.self) { Text(TranscriptTier.label($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(controller.isProcessingMeeting(meeting.directory))
                }
            }
            row("Summary", writer)
            row("Language", content.hasTranscriptFile ? MeetingPageFacts.language(content.metadata?.languageCode) : nil)
            row("Size", MeetingFormat.fileSize(meeting.sizeBytes))
            row("Cover", cover)
        }
        // As wide as its longest line: a grid wraps its column too early.
        .fixedSize()
        .padding(KleothMetrics.spacingL)
    }

    @ViewBuilder
    private func row(_ name: String, _ value: String?) -> some View {
        if let value {
            GridRow {
                label(name)
                Text(value)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func label(_ name: String) -> some View {
        Text(name)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    /// The shown version.
    private var tier: String? {
        content.hasTranscriptFile ? content.metadata?.transcriptTier ?? content.versions.first : nil
    }

    /// Only beside a summary: `meta.json` from an old failed run still names
    /// the model that failed.
    private var writer: String? {
        guard content.summary.value != nil else { return nil }
        return MeetingText.writtenBy(provider: content.metadata?.summaryProvider, model: content.metadata?.model)
    }

    private var cover: String? {
        guard covers.showsCovers, let record = covers.record(for: meeting.directory) else { return nil }
        if record.state == .skipped { return MeetingText.coverSkipped }
        guard meeting.coverImageURL != nil, record.state == .drawn else { return nil }
        return MeetingText.drawnBy(engine: record.engine, look: record.style)
    }
}
