import KleothCore
import SwiftUI

/// Kleoth's window: sidebar, list and page; dictations take the place of list and page.
struct MainWindowView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        WindowSplit()
        // For the Window menu and VoiceOver.
        .navigationTitle(WindowText.title)
        .frame(minWidth: WindowColumns.minimum.width, minHeight: WindowColumns.minimum.height - 52)
        .background {
            GeometryReader { box in
                Color.clear.onChange(of: box.size.width, initial: true) { WindowLayout.shared.resized(to: $1) }
            }
            WindowHook()
            WindowQuestionsView()
        }
        // With a window Kleoth is an app with a Dock icon that ⌘-Tab shows, without one it lives in the menu bar.
        .onAppear {
            AppActivation.shared.windowOpened()
            main.opened()
            screenRecording.reloadRecordings()
        }
        .onDisappear {
            AppActivation.shared.windowClosed()
            main.closed()
            WindowQuestions.shared.windowClosed()
        }
        .onChange(of: controller.recentMeetings) { main.listChanged() }
        .onChange(of: controller.contentRevision) { main.readFacts() }
        .onChange(of: controller.userName) { main.readFacts() }
        .onChange(of: dictation.logRevision) { main.readDictations() }
        .task(id: main.search) { await main.searchFullText() }
    }
}

/// Built again only when the sidebar comes or goes. SwiftUI keeps the content at its old width for good when this view is
/// built again while the sidebar still moves.
private struct WindowSplit: View {
    @ObservedObject private var showsSidebar = WindowLayout.shared.showsSidebar

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { showsSidebar.now ? .all : .detailOnly },
            set: { WindowLayout.shared.set(sidebar: $0 != .detailOnly) }
        )) {
            WindowSidebar()
                .navigationSplitViewColumnWidth(WindowColumns.sidebar - 8)
        } detail: {
            WindowContent()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .clipShape(Sides())
        }
    }

    /// Cuts on the sides only: a cover goes up under the toolbar.
    private struct Sides: Shape {
        func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: 0, dy: -200)) }
    }
}

private struct WindowContent: View {
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        switch main.section {
        case .dictations: DictationsPage()
        case .screenRecordings: ScreenRecordingsPage()
        case .meetings, .notTranscribed, .repeating: MeetingsPage()
        }
    }
}

/// List and page side by side.
struct WindowColumnsView<List: View, Page: View>: View {
    @ObservedObject private var layout = WindowLayout.shared
    private let list: List, page: Page

    init(@ViewBuilder list: () -> List, @ViewBuilder page: () -> Page) {
        self.list = list()
        self.page = page()
    }

    var body: some View {
        HStack(spacing: 0) {
            // At the very left edge a list with sections keeps the first height of the rows drawn at the first opening after a
            // start, whatever comes into them later, until they are scrolled away.
            list.padding(.leading, 1).frame(width: layout.list)
            ColumnDivider()
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MeetingsPage: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    @EnvironmentObject private var after: AfterMeetingController
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        let all = main.all, rows = main.rows(of: all)
        WindowColumnsView {
            VStack(spacing: 0) {
                above(rows)
                if rows.isEmpty {
                    empty(all)
                } else {
                    MeetingsList(days: days(rows), selected: main.callOnPage == nil ? main.selection.ids : [], renaming: main.renaming, controller: controller, covers: covers)
                        .equatable()
                        .id(main.section)
                }
            }
        } page: {
            page
        }
        .toolbar { WindowHeader(title: title(all), count: controller.isFolderReadable && !all.isEmpty ? rows.count : nil, isOnlyForYou: filter) }
    }

    private func title(_ all: [ListedMeeting]) -> String {
        switch main.section {
        case .notTranscribed: WindowText.notTranscribed
        case .repeating(let key): main.repeating(all).first { $0.id == key }?.title ?? WindowText.repeating
        default: WindowText.meetings
        }
    }

    /// What has no transcript has no tasks.
    private var filter: Bool? { main.section == .notTranscribed ? nil : main.isOnlyForYou }

    // MARK: - The list

    @ViewBuilder private func above(_ rows: [ListedMeeting]) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            WindowSearchButton()
            if !main.search.isEmpty { FoundLine(words: main.search) }
            WindowNotices()
            if main.section == .notTranscribed {
                let waiting = MeetingList.toTranscribe(rows)
                if !waiting.isEmpty {
                    Button {
                        let ids = Set(waiting)
                        WindowQuestions.shared.transcribe(controller.recentMeetings.filter { ids.contains($0.id) }, controller: controller)
                    } label: {
                        Text(WindowText.transcribeAll(waiting.count)).frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    // The notice above says why.
                    .disabled(!Keychain.isAvailable)
                }
            }
        }
        .padding(.horizontal, KleothMetrics.spacingM)
        .padding(.vertical, KleothMetrics.spacingS)
    }

    private func days(_ rows: [ListedMeeting]) -> [MeetingsList.Day] {
        let meetings = Dictionary(controller.recentMeetings.map { ($0.id, $0) }) { first, _ in first }, hits = main.hits
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        return MeetingList.days(rows).map { day in
            MeetingsList.Day(id: day.id, title: day.title, rows: day.meetings.compactMap { listed in
                meetings[listed.id].map { meeting in
                    MeetingRowContent(
                        meeting: meeting, day: day.title, time: meeting.startedAt.map(time.string), facts: listed.facts ?? MeetingListFact(),
                        condition: controller.condition(of: meeting), waiting: controller.waitingTitle(of: meeting), unused: controller.unusedTitle(of: meeting),
                        showsCover: covers.showsCovers && (meeting.coverImageURL != nil || covers.isBusy(meeting.directory)),
                        failedActions: after.failedActions(at: meeting.directory), hit: hits[listed.folder])
                }
            })
        }
    }

    @ViewBuilder private func empty(_ all: [ListedMeeting]) -> some View {
        if !controller.isFolderReadable {
            WindowEmpty(WindowText.folderUnreadable((controller.settings.outputDir.path as NSString).abbreviatingWithTildeInPath)) {
                OpenSettingsButton(page: .general)
            }
        } else if all.isEmpty {
            WindowEmpty(SettingsText.noMeetings) {
                Button("Record a Meeting") { Task { await controller.start() } }
                    .kleothProminentButton()
                    .disabled(controller.isRecording)
            }
        } else if !main.search.isEmpty {
            if main.isSearching {
                ProgressView("Searching transcripts…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WindowEmpty(WindowText.noMeetingFound(main.search))
            }
        } else {
            WindowEmpty(WindowText.noMeetingsForYou) {
                Button("Show All") { main.setOnlyForYou(false) }
            }
        }
    }

    // MARK: - The page

    @ViewBuilder private var page: some View {
        let selected = controller.recentMeetings.filter { main.selection.ids.contains($0.id) }
        if let call = main.callOnPage {
            CallPage(id: call, isElsewhere: main.place.isElsewhere) { Task { await controller.stop() } }
        } else if selected.count > 1 {
            SeveralMeetings(meetings: selected)
        } else if let meeting = selected.first {
            MeetingDetailView(meeting: meeting)
                .id(meeting.id)     // another meeting, another page
        } else if controller.recentMeetings.isEmpty {
            NoPage()
        } else {
            NoPage(WindowText.selectMeeting)
        }
    }
}

/// In the place of a page.
struct NoPage: View {
    private let text: String?

    init(_ text: String? = nil) { self.text = text }

    var body: some View {
        Group {
            if let text { WindowEmpty(text) } else { Color.clear }
        }
        // Without the window's title the buttons would move to the left.
        .toolbar { ToolbarItem { Spacer() } }
    }
}

struct OpenSettingsButton: View {
    let page: SettingsPage
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Open Settings") {
            SettingsRouting.shared.go(to: page)
            NSApplication.shared.activate(ignoringOtherApps: true)
            openSettings()
        }
    }
}

/// Several selected: how much it is, and what can be done with all of them.
private struct SeveralMeetings: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    let meetings: [RecentMeeting]

    var body: some View {
        let waiting = meetings.filter { !$0.isProcessed && !$0.isTranscribing }, drawable = covers.drawable(meetings)
        VStack(spacing: KleothMetrics.spacingM) {
            Text(WindowText.several(meetings.count)).font(KleothFont.section)
            if let size { Text(size).foregroundStyle(.secondary) }
            VStack(spacing: KleothMetrics.spacingS) {
                if !waiting.isEmpty {
                    Button { WindowQuestions.shared.transcribe(waiting, controller: controller) } label: {
                        label(WindowText.transcribe(waiting.count, of: meetings.count))
                    }
                    .disabled(!Keychain.isAvailable)
                }
                if !drawable.isEmpty {
                    Button { WindowQuestions.shared.draw(drawable, with: covers) } label: {
                        label(drawable.count == meetings.count ? "Draw Covers" : "Draw \(drawable.count) \(drawable.count == 1 ? "Cover" : "Covers")")
                    }
                }
                Button(role: .destructive) { controller.deleteMeetings(meetings) } label: { label("Move to Trash") }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .toolbar { ToolbarItem { Spacer() } }
    }

    private func label(_ text: String) -> some View { Text(text).frame(width: 190) }

    private var size: String? {
        let length = meetings.compactMap(\.durationSecs).reduce(0, +), bytes = meetings.compactMap(\.sizeBytes).reduce(0, +)
        let parts = [length > 0 ? LengthText.short(length) : nil, MeetingFormat.fileSize(bytes)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension CoverController {
    /// Those a click could draw a cover for: with a summary, without a picture, nothing running on them.
    func drawable(_ meetings: [RecentMeeting]) -> [RecentMeeting] {
        guard engine != nil else { return [] }
        return meetings.filter { $0.hasSummary && $0.coverImageURL == nil && !$0.isTranscribing && !isBusy($0.directory) }
    }
}
