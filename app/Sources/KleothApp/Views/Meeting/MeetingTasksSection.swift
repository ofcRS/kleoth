import AppKit
import KleothCore
import SwiftUI

/// A meeting's ticks. A click shows at once; reads and writes go one after the other on a queue of their own, and a read
/// that began before the last click is dropped (`MeetingTicksState`). A demo writes nothing, but for its own check.
@MainActor final class MeetingTicksModel: ObservableObject {
    @Published private var state: MeetingTicksState
    private let directory: URL
    /// One for all pages: a page opened again reads after what the last one wrote.
    private static let queue = DispatchQueue(label: "dev.kleoth.ticks", qos: .userInitiated)
    /// Only the `page` script sets it, over a copy of invented meetings.
    static var savesInDemo = false

    var ticks: MeetingTicks { state.ticks }
    /// Why the last tick wasn't saved.
    var problem: String? { state.problem }

    /// Reads at once, so the page opens with its ticks.
    init(directory: URL) {
        self.directory = directory
        state = MeetingTicksState(MeetingTaskStore().ticks(in: directory))
        reload()
    }

    func reload() {
        let read = state.now, directory = directory
        Self.queue.async {
            let ticks = MeetingTaskStore().ticks(in: directory)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.state.apply(ticks, asOf: read) } }
        }
    }

    func set(_ done: Bool, for item: ActionItem) {
        guard let click = state.click(done, item), !DemoMode.isOn || Self.savesInDemo else { return }
        let directory = directory
        Self.queue.async {
            let store = MeetingTaskStore()
            var problem: String?
            do {
                try store.set(done, for: item, at: Date(), in: directory)
            } catch MeetingTaskStore.Failure.unreadable {
                // The page says so instead of the boxes' state.
            } catch {
                problem = error.localizedDescription
            }
            let ticks = store.ticks(in: directory), reason = problem
            DispatchQueue.main.async { MainActor.assumeIsolated { self.state.saved(ticks, click: click, problem: reason); MainWindow.shared.readFacts() } }
        }
    }
}

/// Tasks with a box each, owner and due beside them. Nothing without a task.
struct MeetingTasksSection: View {
    let meeting: RecentMeeting
    let summary: MeetingSummary
    @ObservedObject var ticks: MeetingTicksModel
    let userNames: Set<String>
    let isNarrow: Bool
    let marks: PageMarks
    @EnvironmentObject private var after: AfterMeetingController
    @State private var isAdding = false
    @State private var note: MeetingTasksNote.Kind?

    init(meeting: RecentMeeting, summary: MeetingSummary, ticks: MeetingTicksModel, userNames: Set<String>, isNarrow: Bool, marks: PageMarks) {
        self.meeting = meeting
        self.summary = summary
        self.ticks = ticks
        self.userNames = userNames
        self.isNarrow = isNarrow
        self.marks = marks
    }

    var body: some View {
        let tasks = MeetingPageFacts.tasks(summary.actionItems)
        if !tasks.isEmpty {
            MeetingSection("Tasks", detail: MeetingPageFacts.open(tasks, ticks: ticks.ticks).map(MeetingText.openTasks)) {
                CopyLink("Copy Tasks") { MeetingCopyText.tasks(tasks, userNames: userNames, isDone: ticks.ticks.isDone) }
                let open = openItems
                Button("Add to Reminders") { add(open) }
                    .buttonStyle(.link)
                    .font(KleothFont.small)
                    .disabled(!canAdd || open.isEmpty)
                    .help(SettingsText.reminders(everyone: after.settings.remindersEveryone))
            } content: {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                    ForEach(Array(tasks.enumerated()), id: \.offset) { index, item in
                        MeetingTaskRow(
                            index: index, marks: marks, item: item, isDone: ticks.ticks.isDone(item), owner: MeetingPageFacts.owner(item.owner, userNames: userNames),
                            isNarrow: isNarrow, canAdd: canAdd, set: { ticks.set($0, for: item) }, add: { add([item]) })
                    }
                    if ticks.ticks == .unreadable { MeetingTasksNote(.ticksUnreadable) }
                    if let problem = ticks.problem { MeetingTasksNote(.tickNotSaved(problem)) }
                    if let note { MeetingTasksNote(note) }
                }
            }
            .onChange(of: ticks.problem) { _, problem in
                if let problem { VoiceOver.say(MeetingText.tickNotSaved(problem)) }
            }
        }
    }

    private var canAdd: Bool { !isAdding && !DemoMode.isOn }

    /// What the automation would take, without what is ticked or was made.
    private var openItems: [ActionItem] {
        let record = after.record(for: meeting.directory)
        return AfterMeetingReminders.openItems(
            in: summary, userNames: userNames, everyone: after.settings.remindersEveryone,
            made: (record?[.reminders] ?? record?.unreadable[.reminders])?.reminders ?? [], isDone: ticks.ticks.isDone)
    }

    private func add(_ items: [ActionItem]) {
        isAdding = true
        note = nil
        Task {
            let result = await after.addToReminders(items, in: meeting.directory)
            let kind = MeetingTasksNote.Kind.added(result, isReminders: after.isRunning(.reminders, at: meeting.directory))
            isAdding = false
            note = kind
            VoiceOver.say(kind.text)
        }
    }
}

/// One line under the tasks.
struct MeetingTasksNote: View {
    enum Kind: Equatable {
        case ticksUnreadable, tickNotSaved(String)
        /// `isReminders`: what runs for this meeting is Reminders.
        case added(ReminderAddResult, isReminders: Bool)

        var text: String {
            switch self {
            case .ticksUnreadable: MeetingText.ticksUnreadable
            case .tickNotSaved(let reason): MeetingText.tickNotSaved(reason)
            case .added(.added(let count, let there, let list), _): MeetingText.remindersAdded(count, alreadyThere: there, list: list)
            case .added(.busy, let isReminders): MeetingText.remindersBusy(isReminders: isReminders)
            case .added(.noAccess, _): MeetingText.remindersNotAllowed
            case .added(.failed(let reason), _): MeetingText.remindersFailed(reason)
            }
        }
    }

    private let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Text(kind.text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .added(.noAccess, _) = kind {
                Button("Open System Settings") {
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders").map { _ = NSWorkspace.shared.open($0) }
                }
                .buttonStyle(.link)
                .fixedSize()
            }
        }
        .font(KleothFont.small)
    }
}

private struct MeetingTaskRow: View {
    let index: Int
    @ObservedObject var marks: PageMarks
    let item: ActionItem
    /// Nil: the ticks can't be read.
    let isDone: Bool?
    let owner: MeetingPageFacts.Owner
    let isNarrow: Bool
    let canAdd: Bool
    let set: (Bool) -> Void
    let add: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Toggle(isOn: Binding(get: { isDone == true }, set: { set($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    MarkedText(task, .task(index), marks)
                        .strikethrough(isDone == true)
                        .foregroundStyle(isDone == true ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if isNarrow { facts }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.checkbox)
            .disabled(isDone == nil)
            .accessibilityLabel(task)
            .accessibilityValue(([isDone.map { $0 ? "done" : "not done" }, ownerName, due].compactMap { $0 }).joined(separator: ", "))
            .accessibilityAction(named: "Copy", copy)
            .accessibilityAction(named: "Add to Reminders") { if canAdd { add() } }
            buttons
            if !isNarrow {
                AsWideAsNeeded(limit: 180) { facts.multilineTextAlignment(.trailing) }
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Copy", action: copy)
            Button("Add to Reminders", action: add).disabled(!canAdd)
        }
    }

    /// Their room is always there, so nothing moves under the pointer.
    private var buttons: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Button(action: copy) { Image(systemName: "doc.on.doc") }
                .help("Copy")
            Button(action: add) { Image(systemName: "text.badge.plus") }
                .help(MeetingText.addOneToReminders)
                .disabled(!canAdd)
        }
        .buttonStyle(.borderless)
        .font(KleothFont.small)
        .opacity(isHovered ? 1 : 0)
        .allowsHitTesting(isHovered)
        .accessibilityHidden(true)
    }

    private var facts: some View {
        (Text(marks.text(ownerName, at: .owner(index))).fontWeight(owner == .you && isDone != true ? .semibold : .regular)
            .foregroundStyle(owner == .you && isDone != true ? .primary : .secondary)
            + Text(due.map { AttributedString(" · ") + marks.text($0, at: .due(index)) } ?? "").foregroundStyle(.secondary))
            .font(KleothFont.small)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var task: String { MeetingPageFacts.task(item) }
    private var due: String? { MeetingPageFacts.shownDue(item.due) }
    private var ownerName: String { MeetingText.owner(owner) }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(task, forType: .string)
        VoiceOver.say("Copied")
    }
}

/// Its one view's own width, at most `limit`; a longer one wraps. A `frame(maxWidth:)` would take the whole limit
/// from the text beside it.
private struct AsWideAsNeeded: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(ProposedViewSize(width: min(view.sizeThatFits(.unspecified).width, limit), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        subviews.first?.dimensions(in: ProposedViewSize(width: bounds.width, height: nil))[guide]
    }
}

enum VoiceOver {
    @MainActor static func say(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
    }
}
