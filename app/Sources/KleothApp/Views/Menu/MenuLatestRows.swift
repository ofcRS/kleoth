import KleothCore
import SwiftUI

/// Next: today's next event with Record, the others on a click.
struct MenuNextRows: View {
    @EnvironmentObject private var controller: RecordingController
    @ObservedObject private var model = MenuModel.shared
    @State private var showsAll = false

    var body: some View {
        if controller.upcomingEvents.isEmpty {
            // Nothing: an empty timeline would still take the room between two rows.
        } else if model.isOpen {
            TimelineView(.everyMinute) { context in rows(at: context.date) }
        } else {
            rows(at: Date())
        }
    }

    @ViewBuilder private func rows(at now: Date) -> some View {
        let showsAll = showsAll || model.demo?.showsAll == true
        let next = MenuNext(controller.upcomingEvents, showsAll: showsAll, now: now) { $0.end }
        if !next.shown.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                MenuHeading(MenuText.next)
                ForEach(next.shown) { event in
                    MenuRow(title: event.title, line: MeetingRowText.line(time: MenuText.when(start: event.start, now: now), seconds: nil, people: event.people)) {
                        Button(MenuText.record) { model.start { Task { await controller.start(origin: .calendar, event: event.key) } } }
                    }
                }
                if next.canShowLess || next.hidden > 0 {
                    HStack(spacing: KleothMetrics.spacingS) {
                        Button(next.canShowLess ? MenuText.less : MenuText.more(next.hidden)) { self.showsAll.toggle() }
                            .buttonStyle(.link)
                        if next.canShowLess && next.hidden > 0 {
                            Text(MenuText.more(next.hidden)).font(KleothFont.small).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// Latest: three meetings, the last dictation, the last screen recording.
struct MenuLatestRows: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screen: ScreenRecordingController
    @ObservedObject private var model = MenuModel.shared
    @State private var copied = false
    @State private var copiedTask: Task<Void, Never>?
    let isRecording: Bool

    var body: some View {
        let meetings = MenuLatest.meetings(controller.recentMeetings) { MenuBarIcon.counts(controller.condition(of: $0)) }
        VStack(alignment: .leading, spacing: 10) {
            MenuHeading(MenuText.latest)
            if meetings.isEmpty { Text(SettingsText.noMeetings).foregroundStyle(.secondary) }
            ForEach(meetings) { meeting in
                MenuRow(title: meeting.title, line: meeting.startedAt.map { MenuText.day($0) } ?? meeting.date, state: controller.condition(of: meeting),
                        tasks: model.tasks[meeting.directory.path] ?? 0) { MainWindow.shared.show(.meeting(meeting.id)) }
            }
            if let entry = model.dictation {
                let row = MenuLatest.dictation(entry, isRecording: isRecording)
                MenuRow(title: row.title, line: row.line, open: { show(entry) }) {
                    if row.canCopy {
                        Button(copied ? MenuText.copied : MenuText.copy) { copy(entry) }
                    }
                }
            }
            if let last = screen.recordings.first, MenuLatest.showsRecording(last.recordedAt, meetings: meetings.map(\.startedAt)) {
                MenuRow(title: MenuText.screenRecording(last.record?.durationSecs), line: MenuText.day(last.recordedAt)) {
                    MainWindow.shared.show(.screenRecording(last.id))
                }
                .contextMenu {
                    Button(MenuText.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([last.url]) }
                    Button(MenuText.copyPath) { put(last.url.path) }
                }
            }
        }
        .task(id: TaskFacts(folders: meetings.map(\.directory), user: controller.userName, revision: controller.contentRevision)) {
            await model.readTasks(meetings.map(\.directory), userName: controller.userName)
        }
    }

    private struct TaskFacts: Equatable { var folders: [URL], user: String, revision: Int }

    private func show(_ entry: DictationLogEntry) {
        MainWindow.shared.show(.dictations)
        MainWindow.shared.open(dictation: entry.id)
    }

    private func copy(_ entry: DictationLogEntry) {
        put(DictationListing.text(entry))
        copiedTask?.cancel()
        copied = true
        copiedTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
    }

    private func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct MenuHeading: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A title over a line. The whole of it opens what it is; a button beside it is another one.
private struct MenuRow<Trailing: View>: View {
    private let title: String, line: String?
    private let state: MeetingCondition?, tasks: Int
    private let open: (() -> Void)?
    private let trailing: Trailing

    init(title: String, line: String?, open: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, line: line, state: nil, tasks: 0, open: open, trailing: trailing())
    }

    fileprivate init(title: String, line: String?, state: MeetingCondition?, tasks: Int, open: (() -> Void)?, trailing: Trailing) {
        self.title = title
        self.line = line
        self.state = state
        self.tasks = tasks
        self.open = open
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            if let open {
                Button(action: open) { words }.buttonStyle(.kleothRow)
            } else {
                words
            }
            trailing.controlSize(.small)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.tail)
            if let line {
                HStack(spacing: KleothMetrics.spacingXS) {
                    Text(line).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    if let state, state.rowText != nil {
                        dot
                        MeetingStateLabel(state)
                    } else if tasks > 0 {
                        dot
                        Text(MenuText.tasksForYou(tasks)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(KleothFont.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var dot: some View { Text("·").foregroundStyle(.secondary).accessibilityHidden(true) }
}

extension MenuRow where Trailing == EmptyView {
    init(title: String, line: String?, state: MeetingCondition? = nil, tasks: Int = 0, open: @escaping () -> Void) {
        self.init(title: title, line: line, state: state, tasks: tasks, open: open, trailing: EmptyView())
    }
}
