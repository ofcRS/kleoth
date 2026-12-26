import AppKit
import Combine
import KleothCore
import QuickLook
import SwiftUI

/// What an open meeting page has: its files, its ticks, its player. One per meeting (`.id(meeting.id)`).
@MainActor final class MeetingPageModel: ObservableObject {
    /// The small files, read at once, so nothing jumps.
    @Published private(set) var content: MeetingPageContent
    /// Read in the background; nil until then.
    @Published private(set) var transcript: MeetingPageContent.Part<Transcript>?
    /// There is sound that can be played.
    @Published private(set) var canPlay = false

    /// The page opened last.
    static weak var shown: MeetingPageModel?
    /// macOS doesn't let a view's Reduce Motion be set.
    static var demoReducesMotion = false
    /// Covers a demo's click would have opened in Quick Look.
    var demoOpened: [URL] = []

    // The page watches none of these: each would lay the whole transcript out again.
    let ticks: MeetingTicksModel
    let drawing = TranscriptDrawing()
    let player = MeetingPlayer()
    let scroll = MeetingPageScroll()
    let clipboard = MeetingPageClipboard()
    let title = MeetingTitleEditor()
    let find = MeetingFind()

    private let directory: URL
    private var readings = 0
    private var watching: Set<AnyCancellable> = []

    init(directory: URL) {
        self.directory = directory
        content = MeetingPageContent(from: directory)
        ticks = MeetingTicksModel(directory: directory)
        player.playing.$index.sink { [weak self] turn in
            MainActor.assumeIsolated {
                guard let self, self.scroll.isFollowing else { return }
                self.show(turn)
            }
        }
        .store(in: &watching)
        find.page = self
        drawing.isOnItsWay = { [weak scroll] in scroll?.isWaitingForTurn ?? false }
        drawing.onWhole = { [weak scroll] in scroll?.finishHold() }
        // The first one is taken when the page opens.
        MainWindow.shared.finding.dropFirst().sink { [weak self] _ in MainActor.assumeIsolated { self?.takeFinding() } }.store(in: &watching)
        // Also gone when the sound can't go on after headphones came or went.
        player.$isLoaded.removeDuplicates().sink { [weak self] isLoaded in
            MainActor.assumeIsolated { self?.canPlay = isLoaded }
        }
        .store(in: &watching)
    }

    /// Show All and Show Less. What the reader looks at now is the overview.
    func toggleOverview() {
        scroll.endHold()
        find.marks.showsWholeOverview.toggle()
    }

    // MARK: - Reading

    /// `sound`: nil while it is saved, or without any.
    func open(sound: URL?) {
        Self.shown = self
        player.load(sound)
        PageCommands.shared.update()
        takeFinding()
        readTranscript()
    }

    /// Something changed, in this meeting or another one.
    func reload(sound: URL?) {
        content = MeetingPageContent(from: directory)
        ticks.reload()
        player.reloadIfReplaced()
        player.load(sound)
        find.contentChanged()
        readTranscript()
    }

    /// The next page opens before this one closes.
    func close() {
        readings += 1
        player.stop()
        find.close()
        if Self.shown === self { Self.shown = nil }
        PageCommands.shared.update()
    }

    /// One equal to the shown one changes nothing, and a reading that another one has overtaken is dropped.
    private func readTranscript() {
        readings += 1
        guard content.hasTranscriptFile else {
            transcript = .missing
            player.timeline = nil
            find.contentChanged()
            return
        }
        if case .missing? = transcript { transcript = nil }
        let reading = readings, directory = directory, shown = transcript?.value
        Task { [weak self] in
            let new = await Task.detached(priority: .userInitiated) { () -> (MeetingPageContent.Part<Transcript>, TranscriptTimeline?)? in
                let read = MeetingPageContent.transcript(in: directory)
                if let shown, read.value == shown { return nil }
                return (read, read.value.map(TranscriptTimeline.init))
            }.value
            guard let self, self.readings == reading, let (read, timeline) = new else { return }
            let waits = self.scroll.isWaitingForTurn
            self.drawing.forgetPlaces()
            self.scroll.endHold()
            self.transcript = read
            self.player.timeline = timeline
            self.find.contentChanged(goes: waits)
        }
    }

    // MARK: - Playing

    func togglePlaying() {
        let follows = !player.isPlaying && scroll.transcriptIsOnScreen
        player.toggle()
        guard follows else { return }
        scroll.isFollowing = true
        show(player.playing.index)
    }

    /// A click on a time.
    func play(from seconds: Double) {
        guard player.isLoaded, seconds < player.duration else { return }
        scroll.isFollowing = true
        player.play(from: seconds)
        show(player.playing.index)
    }

    /// For a demo's checks: where the page should be.
    func showHeardTurn() {
        if let turn = player.playing.index { scroll.show(turn: turn, isAnimated: false) }
    }

    // MARK: - Keys

    /// Has the focus when the page has it (`MeetingPageFocus`).
    fileprivate weak var keyView: NSView?
    var hasKeys: Bool { keyView.map { $0.window?.firstResponder === $0 } ?? false }

    func takeKeys() { keyView?.window?.makeFirstResponder(keyView) }

    /// With words selected. One closure for the page's whole life: `onKeyPress` puts it into the environment, and a new
    /// one at every change of the page would lay the whole transcript out again.
    private(set) lazy var press: (KeyPress) -> KeyPress.Result = { [weak self] press in
        MainActor.assumeIsolated {
            guard let self, self.scroll.hasSelectedWords else { return .ignored }
            return self.handle(press.key, press.modifiers, isRepeat: press.phase == .repeat) ? .handled : .ignored
        }
    }

    /// Only with the focus on the page or on selected words: text fields, the list and a focused button keep their keys.
    fileprivate func handle(_ key: KeyEquivalent, _ modifiers: EventModifiers, isRepeat: Bool) -> Bool {
        let modifiers = modifiers.intersection([.command, .option, .control, .shift])
        if canPlay {
            switch (key, modifiers) {
            case (.space, []):
                if !isRepeat { togglePlaying() }
                return true
            case (.leftArrow, .option):
                player.skip(-15)
                return true
            case (.rightArrow, .option):
                player.skip(15)
                return true
            default: break
            }
        }
        if key == .escape, modifiers.isEmpty, find.isOn {
            closeFind()
            return true
        }
        return modifiers.isEmpty && scroll.scroll(by: key)
    }

    // MARK: - Finding

    var turns: Int { transcript?.value?.utterances.count ?? 0 }
    /// Of the page's column. Set as the page is drawn.
    var columnWidth: CGFloat = 0 { didSet { drawing.textWidth = max(0, MeetingTranscriptSection.textWidth(columnWidth)) } }

    /// The first turn on the screen; nil above the transcript.
    var topTurn: Int? {
        scroll.transcriptAbove.flatMap { above in transcript?.value.flatMap { PageFind.turn(at: above, of: $0.utterances) } }
    }

    /// The bar's field had the keys: they go to the page.
    func closeFind() {
        let window = keyView?.window, hadKeys = (window?.firstResponder as? NSTextView)?.delegate is FindField.Field
        find.close()
        if hadKeys { takeKeys() }
    }

    func findChanged() { if Self.shown === self { PageCommands.shared.update() } }

    /// A row of the find panel was opened: at its words, the player there and silent.
    private func takeFinding() {
        // SwiftUI can keep the model of a page that is gone, and it would take what is meant for the next one.
        guard Self.shown === self, let finding = MainWindow.shared.finding.value, finding.meeting == directory.path else { return }
        MainWindow.shared.finding.value = nil
        find.open(finding.hit, words: finding.words)
        if let start = finding.hit.start { player.ready(at: start) } else { player.pause() }
    }

    func go(to place: PageFind.Place, _ range: Range<Int>?, isAnimated: Bool) {
        scroll.isFollowing = false
        let offset = range?.upperBound ?? 0
        switch place {
        case .title:
            scroll.goToRest()
        case .turn(let turn):
            guard let turns = transcript?.value?.utterances, turns.indices.contains(turn) else { return }
            hold(turn, down: MeetingTranscriptSection.above(offset, in: turns[turn].text, width: drawing.textWidth), isAnimated: isAnimated)
        case .overview:
            guard let overview = MeetingPageFacts.overview(content.summary.value?.overview) else { return }
            if let range, range.upperBound > overview.first.utf16.count, !find.marks.showsWholeOverview { find.marks.showsWholeOverview = true }
            scroll.show(held: MeetingFind.id(place), down: TextHeight.above(
                offset, in: MeetingPageFacts.whole(overview), lineSpacing: 3, width: columnWidth), isAnimated: isAnimated, holds: false)
        default:
            scroll.show(held: MeetingFind.id(place), down: 0, isAnimated: isAnimated, holds: false)
        }
    }

    /// For VoiceOver.
    func line(at place: PageFind.Place) -> String? {
        PageFind.parts(title: find.title, summary: content.summary.value, checks: content.checks, transcript: transcript?.value, userNames: find.userNames)
            .first { $0.place == place }.map { String($0.text.prefix(200)) }
    }

    // MARK: -

    /// A turn that isn't drawn yet waits for its block: drawing everything up to it at once would stop the window for
    /// seconds. Another turn takes its place.
    private func show(_ turn: Int?) {
        guard let turn, let turns = transcript?.value?.utterances, turns.indices.contains(turn) else { return }
        if drawing.isWhole(turns.count) { scroll.show(turn: turn, isAnimated: true) } else { hold(turn, down: 0, isAnimated: false) }
    }

    /// Also while the transcript is drawn: then it stays there until all is.
    private func hold(_ turn: Int, down: CGFloat, isAnimated: Bool) {
        guard let turns = transcript?.value?.utterances else { return }
        let isWhole = drawing.isWhole(turns.count)
        scroll.show(held: MeetingTranscriptSection.turnID(turn), down: down, isAnimated: isAnimated && isWhole, holds: !isWhole)
        drawing.want(turn, of: turns)
    }
}

/// A meeting's page: the summary, the tasks, the transcript, a player over the bottom, and Copy and "…" in the toolbar.
/// It loads the parts and puts them in order.
struct MeetingDetailView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    @EnvironmentObject private var after: AfterMeetingController
    @StateObject private var page: MeetingPageModel
    /// The cover in the Quick Look panel.
    @State private var previewURL: URL?

    private let meeting: RecentMeeting

    init(meeting: RecentMeeting) {
        self.meeting = meeting
        _page = StateObject(wrappedValue: MeetingPageModel(directory: meeting.directory))
    }

    var body: some View {
        let commands = commands
        let cover = covers.showsCovers ? meeting.coverImageURL.map { MeetingCover($0, modifiedAt: meeting.coverModifiedAt) } : nil
        let head = cover?.head ?? .none
        let _ = page.scroll.head = head
        let _ = page.find.title = controller.waitingTitle(of: meeting)?.title ?? meeting.title
        let _ = page.find.userNames = userNames
        // Also keeps the split view from asking for the page's ideal size, which lays out the whole transcript.
        GeometryReader { pane in
            let isNarrow = pane.size.width < MeetingPageMetrics.narrow
            let sides = 2 * (isNarrow ? MeetingPageMetrics.narrowSidePadding : MeetingPageMetrics.sidePadding)
            let _ = page.columnWidth = min(MeetingPageMetrics.column, pane.size.width - sides)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        MeetingCoverBox(head: head) {
                            if let cover {
                                MeetingCoverPicture(
                                    meeting: meeting, cover: cover, hasSummary: summary != nil,
                                    open: { openCover(cover.file) }, scrollToRating: page.scroll.showRating)
                            }
                        }
                        .background { MeetingPageMarker(part: .picture, scroll: page.scroll) }
                        parts(commands, isNarrow: isNarrow, isWide: pane.size.width > 640)
                            .frame(maxWidth: MeetingPageMetrics.column, alignment: .leading)
                            .padding(.horizontal, isNarrow ? MeetingPageMetrics.narrowSidePadding : MeetingPageMetrics.sidePadding)
                            .padding(.bottom, MeetingPageMetrics.bottomPadding)
                            .frame(maxWidth: .infinity)
                            // A short page rests too.
                            .frame(
                                minHeight: pane.size.height + pane.safeAreaInsets.top - CoverPlace(width: pane.size.width, head: head).band,
                                alignment: .top)
                    }
                    .background { MeetingPageMarker(part: .page, scroll: page.scroll) }
                    .background { MeetingPageScroller(scroll: page.scroll, proxy: proxy) }
                }
                // From the window's top: the picture lies under the toolbar.
                .ignoresSafeArea(edges: .top)
                // The scroller begins under the bar.
                .contentMargins(.top, CoverPlace.bar, for: .scrollIndicators)
                .kleothSoftScrollEdge()
                .mask { fade.ignoresSafeArea() }
            }
            .overlay(alignment: .top) { MeetingBarLine(bar: page.scroll.bar).ignoresSafeArea(edges: .top) }
            .overlay(alignment: .bottom) {
                if page.canPlay { player(isNarrow: isNarrow) }
            }
        }
        .background {
            // Behind the page, not the page itself: that would take Space from a text field in it.
            MeetingPageFocus(page: page)
            MeetingPageWindow()
            // The menu's item has no shortcut before the menu was opened.
            Button("Copy Summary") { summaryMarkdown.map(page.clipboard.copy) }
                .keyboardShortcut(MeetingCopyMenu.shortcut)
                .disabled(summary == nil)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onKeyPress(phases: [.down, .repeat], action: page.press)
        .frame(minWidth: 440, minHeight: 320)
        .toolbar {
            MeetingBarItem(scroll: page.scroll, find: page.find, title: meeting.title, cover: cover, modifiedAt: meeting.coverModifiedAt)
            ToolbarItem {
                MeetingCopyMenu(
                    meeting: meeting, clipboard: page.clipboard, summary: summaryMarkdown,
                    tasks: { summary.flatMap { copiedTasks($0) } }, transcript: transcriptPart == .readable ? transcript : nil)
            }
            ToolbarItem {
                MeetingMoreMenu(
                    meeting: meeting, commands: commands, runs: runs, hasSummary: summary != nil,
                    scrollToRating: page.scroll.showRating, renameSpeakers: { renameSpeakers(nil) })
            }
        }
        .quickLookPreview($previewURL)
        // Remove Cover while the panel is open: the file is in the Trash. New Cover: another picture at the same place.
        .onChange(of: meeting.coverImageURL) { _, _ in previewURL = nil }
        .onChange(of: meeting.coverModifiedAt) { _, _ in previewURL = nil }
        .onAppear { page.open(sound: sound) }
        .onDisappear { page.close() }
        .onChange(of: controller.contentRevision) { _, _ in page.reload(sound: sound) }
        // Its files are there once it is saved. A sound can come later.
        .onChange(of: isBeingSaved) { _, _ in page.reload(sound: sound) }
        .onChange(of: sound) { _, sound in page.player.load(sound) }
        // The lines name the AI that Automatic comes to now, not at launch.
        .task { await controller.refreshProviderStatus() }
    }

    // MARK: - The parts, in order

    private func parts(_ commands: MeetingPageCommands, isNarrow: Bool, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXL) {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXL) {
                MeetingPageHeader(meeting: meeting, content: page.content, editor: page.title, scroll: page.scroll, marks: page.find.marks, userNames: userNames)
                cards(.underFacts)
            }
            .padding(.top, MeetingPageScroll.titleTop(page.scroll.head))
            // What is read below stays where it is when this gets higher or lower.
            .background { MeetingPageMarker(part: .top, scroll: page.scroll) }
            texts(commands, isNarrow: isNarrow, isWide: isWide)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func texts(_ commands: MeetingPageCommands, isNarrow: Bool, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXL) {
            switch page.content.summary {
            case .missing:
                EmptyView()
            case .unreadable(let savedText):
                MeetingPartNotice(MeetingText.summaryUnreadable, savedText: savedText, file: file("summary.json"))
            case .value(let summary):
                MeetingSummaryText(summary.tldr, marks: page.find.marks)
                MeetingTasksSection(meeting: meeting, summary: summary, ticks: page.ticks, userNames: userNames, isNarrow: isNarrow, marks: page.find.marks)
            }
            if covers.showsCovers, meeting.coverImageURL != nil {
                MeetingRating(meeting: meeting, isWide: isWide)
                    .id(MeetingPageScroll.ratingID)
            }
            MeetingChecksSection(page.content.checks, canPlay: page.canPlay, marks: page.find.marks) { play(from: $0) }
            if let summary {
                if let overview = MeetingPageFacts.overview(summary.overview) {
                    MeetingOverviewSection(first: overview.first, rest: overview.rest, marks: page.find.marks, toggle: page.toggleOverview)
                }
                MeetingSaidSection(highlights: summary.perSpeakerHighlights, transcript: transcript, isNarrow: isNarrow, marks: page.find.marks)
            }
            cards(.aboveTranscript)
            transcriptSection(canRename: commands.items.contains { $0.command == .renameSpeakers && $0.isEnabled }, isNarrow: isNarrow)
            if summary != nil {
                AfterMeetingActionsView(directory: meeting.directory, waitsForSummary: meeting.status.outdatedSummary)
            }
        }
    }

    private func cards(_ place: MeetingStateCards.Place) -> some View {
        MeetingStateCards(meeting: meeting, content: page.content, transcript: transcriptPart, runs: runs, place: place)
    }

    @ViewBuilder
    private func transcriptSection(canRename: Bool, isNarrow: Bool) -> some View {
        switch transcriptPart {
        case .missing:
            EmptyView()
        case .unreadable:
            MeetingPartNotice(MeetingText.transcriptUnreadable, savedText: savedTranscript, file: file("transcript.json"))
        case .empty:
            MeetingPartNotice(MeetingText.noWords)
        case .unread, .readable:
            MeetingTranscriptSection(
                transcript: transcript, drawing: page.drawing, playing: page.player.playing, marks: page.find.marks, scroll: page.scroll,
                tier: page.content.metadata?.transcriptTier ?? page.content.versions.first,
                canPlay: page.canPlay, canRename: canRename, isNarrow: isNarrow,
                play: { turn in transcript?.utterances[turn].start.map { play(from: $0) } },
                rename: { renameSpeakers($0) })
                .background { MeetingPageMarker(part: .transcript, scroll: page.scroll) }
        }
    }

    private func player(isNarrow: Bool) -> some View {
        MeetingPlayerBar(player: page.player, isNarrow: isNarrow, toggle: page.togglePlaying) { page.takeKeys() }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
    }

    /// The page fades out under the player and ends at the slim bar. A mask: a gradient over it would need the window's colour, which the
    /// desktop picture tints.
    private var fade: some View {
        VStack(spacing: 0) {
            MeetingBarHole(bar: page.scroll.bar)
            Color.black
            LinearGradient(
                stops: [.init(color: .black, location: 0), .init(color: page.canPlay ? .clear : .black, location: 0.7)],
                startPoint: .top, endPoint: .bottom)
                .frame(height: MeetingPageMetrics.bottomPadding)
        }
    }

    // MARK: - What it shows

    private var summary: MeetingSummary? { page.content.summary.value }
    private var transcript: Transcript? { page.transcript?.value }

    private var savedTranscript: String? {
        if case .unreadable(let savedText)? = page.transcript { return savedText }
        return nil
    }

    private var transcriptPart: MeetingPageCommands.Part {
        page.content.hasTranscriptFile ? .init(transcript: page.transcript) : .missing
    }

    private var userNames: Set<String> {
        AfterMeetingReminders.userNames(speakerNames: page.content.speakerNames, userName: controller.userName)
    }

    /// What a new summary sets off.
    private var runs: [AfterSummaryStep] { after.afterSummary(in: meeting.directory) }

    private var isBeingSaved: Bool {
        switch controller.condition(of: meeting).state {
        case .saving, .recording: return true
        default: return false
        }
    }

    /// Nil while it is saved, or without any.
    private var sound: URL? { isBeingSaved ? nil : RecordingController.meetingAudioURL(in: meeting.directory) }

    private var commands: MeetingPageCommands {
        let obstacle = MeetingRetry.summarize.obstacle(
            summary: controller.providerStatus?.summary, pick: controller.settings.effectiveProviderSettings.pick,
            hasCloudKey: controller.hasElevenLabsKey)
        return MeetingPageCommands(
            state: controller.condition(of: meeting).state, transcript: transcriptPart, summary: .init(summary: page.content.summary),
            versions: page.content.versions,
            hasSound: page.content.hasUnfinishedSound || RecordingController.meetingAudioURL(in: meeting.directory) != nil,
            hasCloudKey: controller.hasElevenLabsKey, canSummarize: obstacle == nil && controller.aiInUse(.summary) != .notSetUp)
    }

    private func file(_ name: String) -> URL { meeting.directory.appendingPathComponent(name) }

    // MARK: - Copying

    private var summaryMarkdown: String? {
        summary.map {
            MarkdownRenderer.render(
                summary: $0, transcript: Transcript(utterances: []),
                metadata: page.content.metadata ?? MeetingMetadata(title: meeting.title, date: meeting.date), includeTranscript: false)
        }
    }

    private func copiedTasks(_ summary: MeetingSummary) -> String? {
        let tasks = MeetingPageFacts.tasks(summary.actionItems)
        return tasks.isEmpty ? nil : MeetingCopyText.tasks(tasks, userNames: userNames, isDone: page.ticks.ticks.isDone)
    }

    // MARK: - Clicks and keys

    private func openCover(_ file: URL) {
        // The panel would come up on the user's screen.
        if DemoMode.isOn { page.demoOpened.append(file) } else { previewURL = file }
    }

    private func play(from seconds: Double) {
        page.play(from: seconds)
        page.takeKeys()
    }

    private func renameSpeakers(_ speakerId: String?) {
        guard let transcript else { return }
        WindowQuestions.shared.renameSpeakers(of: transcript, in: meeting.directory, startingWith: speakerId)
    }
}

/// Has the focus for the page, behind it. An AppKit view: SwiftUI's `focusable` takes the focus too, but its `FocusState`
/// is told so only for the first meeting opened in a window, and Space did nothing for every other one.
private struct MeetingPageFocus: NSViewRepresentable {
    let page: MeetingPageModel

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.page = page
        page.keyView = view
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {}

    final class KeyView: NSView {
        weak var page: MeetingPageModel?

        override var acceptsFirstResponder: Bool { true }
        override func isAccessibilityElement() -> Bool { false }

        override func keyDown(with event: NSEvent) {
            guard let key = event.charactersIgnoringModifiers?.first, let page else { return super.keyDown(with: event) }
            var modifiers: EventModifiers = []
            for (flag, modifier) in [(NSEvent.ModifierFlags.command, EventModifiers.command), (.option, .option), (.control, .control), (.shift, .shift)]
            where event.modifierFlags.contains(flag) { modifiers.insert(modifier) }
            if !page.handle(KeyEquivalent(key), modifiers, isRepeat: event.isARepeat) { super.keyDown(with: event) }
        }
    }
}
