import AppKit
import Combine
import KleothCore
import SwiftUI

/// Everything a row shows.
struct MeetingRowContent: Equatable, Identifiable {
    var meeting: RecentMeeting
    var day: String
    var time: String?
    var facts: MeetingListFact
    var condition: MeetingCondition
    /// A typed title that isn't saved yet.
    var waiting: RecordingController.WaitingTitle?
    /// A typed title that wasn't used.
    var unused: String?
    var showsCover: Bool
    var failedActions: [AfterMeetingAction]
    /// Where the search found its words.
    var hit: MeetingSearchHit?

    var id: RecentMeeting.ID { meeting.id }
    var title: String { waiting?.title ?? meeting.title }

    var spoken: String {
        MeetingRowText.spoken(.init(
            title: title, state: condition.spoken, day: day, time: time, seconds: meeting.durationSecs, people: facts.people,
            tasks: facts.openTasksForYou, failedActions: failedActions.map(\.title), found: hit.map { "\(WindowText.place(of: $0)): \($0.snippet)" }))
    }
}

/// The meetings by day. Its own `Equatable` view: with several hundred rows built again at every step of a dragged edge
/// the window would lag.
struct MeetingsList: View, @MainActor Equatable {
    struct Day: Equatable, Identifiable {
        var id: String, title: String, rows: [MeetingRowContent]
    }

    let days: [Day]
    let selected: Set<RecentMeeting.ID>
    let renaming: RecentMeeting.ID?
    // Not observed: the rows have what they need.
    let controller: RecordingController
    let covers: CoverController

    @State private var found = Found()
    private final class Found { weak var table: NSTableView? }
    /// What the list was last built from, for the demo's checks.
    static private(set) var shownInDemo: [Day] = []

    static func == (one: Self, other: Self) -> Bool {
        one.days == other.days && one.selected == other.selected && one.renaming == other.renaming
    }

    var body: some View {
        let _ = DemoMode.isOn ? Self.shownInDemo = days : ()
        ScrollViewReader { scroll in
            List(selection: Binding(get: { selected }, set: { MainWindow.shared.pick($0) })) {
                ForEach(days) { day in
                    Section {
                        ForEach(day.rows) { row in
                            MeetingRow(content: row, isRenaming: renaming == row.id) { MainWindow.shared.wantsKeys = true }
                                .equatable()
                                // The day's name stands there, without a line.
                                .listRowSeparator(row.id == day.rows.first?.id ? .hidden : .automatic, edges: .top)
                        }
                    } header: {
                        Text(day.title)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            // The set is what was clicked: all selected ones, or the row under the pointer when it isn't one of them.
            .contextMenu(forSelectionType: RecentMeeting.ID.self) { menu(for: $0) } primaryAction: { ids in
                if ids.count == 1, !FindPanel.shared.isSameReturn, let meeting = meetings(ids).first { MainWindow.shared.rename(meeting) }
            }
            .onDeleteCommand { controller.deleteMeetings(meetings(selected)) }
            // The bar on the page. What is selected and found stays.
            .onExitCommand { MeetingPageModel.shown?.closeFind() }
            // Built anew, it stands at its top.
            .onAppear { DispatchQueue.main.async { show(scroll) } }
            .onReceive(MainWindow.shared.keysWanted) { show(scroll) }
            // A row out of sight has no field.
            .onChange(of: renaming) { _, renaming in if renaming != nil { show(scroll) } }
        }
        .background(ListMarker { [found] in found.table = $0 })
    }

    /// Brings the selected row into sight.
    private func show(_ scroll: ScrollViewProxy) {
        let selected = MainWindow.shared.selection.ids
        // As the table counts: every day's name is a row.
        let all = days.flatMap { [nil] + $0.rows.map(Optional.some) }
        guard let place = all.firstIndex(where: { $0.map { selected.contains($0.id) } ?? false }), let first = all[place]?.id else { return }
        scroll.scrollTo(first)
        // SwiftUI leaves a row from above half under the day's name, which stays over the list.
        DispatchQueue.main.async {
            guard let table = found.table, table.numberOfRows == all.count, let list = table.enclosingScrollView,
                  MainWindow.shared.selection.ids == selected else { return }
            // A row far from those drawn is shown as selected, but the arrow keys would go on from the one before.
            // The call's page has no row: one selected here would take the page away.
            if selected.count == 1, MainWindow.shared.renaming == nil, MainWindow.shared.callOnPage == nil, table.selectedRowIndexes != [place] {
                table.selectRowIndexes([place], byExtendingSelection: false)
            }
            let top = place == 1 ? 0 : table.rect(ofRow: place).minY - table.rect(ofRow: 0).height
            guard table.visibleRect.minY > top else { return }
            list.contentView.scroll(to: CGPoint(x: list.contentView.bounds.minX, y: top))
            list.reflectScrolledClipView(list.contentView)
        }
    }

    private func meetings(_ ids: Set<RecentMeeting.ID>) -> [RecentMeeting] { controller.recentMeetings.filter { ids.contains($0.id) } }

    @ViewBuilder private func menu(for ids: Set<RecentMeeting.ID>) -> some View {
        let meetings = meetings(ids)
        if !meetings.isEmpty {
            if meetings.count == 1, meetings[0].hasMetadata, !meetings[0].isTranscribing {
                Button("Rename") { MainWindow.shared.rename(meetings[0]) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(meetings.map(\.directory)) }
            let drawable = covers.drawable(meetings)
            if !drawable.isEmpty {
                Button(drawable.count == 1 ? "Draw Cover" : "Draw Covers for \(drawable.count) Meetings") {
                    WindowQuestions.shared.draw(drawable, with: covers)
                }
            }
            let transcribed = meetings.filter { $0.isProcessed && !$0.isTranscribing }
            if !transcribed.isEmpty {
                Button("Remove Transcription…") { WindowQuestions.shared.removal = transcribed }
            }
            Divider()
            Button(role: .destructive) { controller.deleteMeetings(meetings) } label: {
                Label(meetings.count > 1 ? "Move \(meetings.count) to Trash" : "Move to Trash", systemImage: "trash")
            }
        }
    }
}

/// Finds the list's `NSTableView` among the window's, for the sidebar is one too, and gives it the keys when they are
/// wanted.
struct ListMarker: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("dev.kleoth.window.list")

    /// Called when the table was found, and at every change of the list.
    var setUp: @MainActor (NSTableView) -> Void = { _ in }

    func makeNSView(context: Context) -> KeyTaker { KeyTaker() }

    func updateNSView(_ view: KeyTaker, context: Context) {
        view.found = { table in
            if table.identifier != Self.identifier { table.identifier = Self.identifier }
            setUp(table)
        }
        view.update()
    }

    /// The one that ends where this marker does: a list goes on under the sidebar, and the sidebar is a table too.
    fileprivate static func table(behind view: NSView) -> NSTableView? {
        func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
        let end = view.convert(view.bounds, to: nil).maxX
        var above = view.superview
        while let holder = above {
            if let table = tables(holder).last(where: { table in
                table.enclosingScrollView.map { abs($0.convert($0.bounds, to: nil).maxX - end) < 2 } ?? false
            }) { return table }
            above = holder.superview
        }
        return nil
    }
}

/// Gives the list the keys. A list that has just come has its table a few turns later, SwiftUI can
/// make another one, and AppKit gives a new window's keys to the search field: so it looks again for a moment.
final class KeyTaker: NSView {
    /// The list's table is there, or another one.
    var found: (NSTableView) -> Void = { _ in }
    private weak var table: NSTableView?
    private var wanted: AnyCancellable?
    private var turns = 0
    /// How many turns the view has had the keys.
    private var held = 0
    private var isLooking = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wanted = nil
        guard window != nil else { return }
        look()
        wanted = MainWindow.shared.keysWanted.sink { [weak self] in MainActor.assumeIsolated { self?.look() } }
    }

    /// Something changed in the list.
    func update() {
        if let table, table.window != nil { found(table) }
        look()
    }

    private func look() {
        turns = 40
        held = 0
        if !isLooking {
            isLooking = true
            next()
        }
    }

    private func next(after seconds: Double = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.turn() }
    }

    private func turn() {
        turns -= 1
        isLooking = window != nil && turns > 0
        guard let window, isLooking else {
            // Not for a list that comes later: the user is somewhere else by then.
            if window != nil, MainWindow.shared.wantsKeys { MainWindow.shared.wantsKeys = false }
            return
        }
        look(in: window)
        next(after: 0.05)
    }

    private func look(in window: NSWindow) {
        guard let now = ListMarker.table(behind: self) else { return }
        if now !== table {
            table = now
            found(now)
        }
        guard MainWindow.shared.wantsKeys else { return }
        // The panel over the window has them, and gives them back itself.
        guard !FindPanel.shared.isOpen else { return MainWindow.shared.wantsKeys = false }
        if window.firstResponder === now { held += 1 } else { window.makeFirstResponder(now) }
        if held > 2 { MainWindow.shared.wantsKeys = false }
    }

    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct MeetingRow: View, @MainActor Equatable {
    let content: MeetingRowContent
    let isRenaming: Bool
    /// Renamed, or not: the list has the keys again.
    var done: () -> Void = {}

    static func == (one: Self, other: Self) -> Bool { one.content == other.content && one.isRenaming == other.isRenaming }

    var body: some View {
        if isRenaming {
            layout.accessibilityElement(children: .contain)
        } else {
            layout
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(content.spoken)
                .accessibilityHint(content.facts.firstSentence ?? "")
        }
    }

    private var layout: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if isRenaming { MeetingRowTitle(editor: MainWindow.shared.title, old: content.meeting.title, done: done) } else { titleAndSentence }
                Text(MeetingRowText.line(time: content.time, seconds: content.meeting.durationSecs, people: content.facts.people))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !isRenaming, let reason = content.waiting?.reason ?? content.unused.map(MeetingText.titleNotUsed) { problem(reason) }
                if let hit = content.hit, hit.kind != .title { FoundSnippet(hit: hit) }
                state
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if content.showsCover { MeetingCoverTile(meeting: content.meeting, size: 56) }
        }
        .padding(.vertical, 6)
    }

    /// The sentence only beside a title of one line.
    @ViewBuilder private var titleAndSentence: some View {
        let title = Text(content.title).font(.system(size: 13, weight: .semibold))
        if let sentence = content.facts.firstSentence {
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 3) {
                    title.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Text(sentence)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                title.lineLimit(2)
            }
        } else {
            title.lineLimit(2)
        }
    }

    @ViewBuilder private var state: some View {
        let failed = content.condition.state.isWorking ? [] : content.failedActions
        if content.condition.rowText != nil || !failed.isEmpty {
            HStack(spacing: KleothMetrics.spacingXS) {
                MeetingStateLabel(content.condition)
                if !failed.isEmpty {
                    let names = failed.map(\.title).joined(separator: ", ")
                    if content.condition.rowText == nil {
                        problem(failed.count == 1 ? "\(names) failed" : "\(failed.count) automations failed", symbol: "exclamationmark.arrow.circlepath")
                            .help("After this meeting, failed: \(names). Details on the meeting page.")
                    } else {
                        Image(systemName: "exclamationmark.arrow.circlepath")
                            .font(.system(size: 11))
                            .foregroundStyle(KleothPalette.failureTint)
                            .help("After this meeting, failed: \(names). Details on the meeting page.")
                    }
                }
            }
        }
    }

    private func problem(_ text: String, symbol: String = "exclamationmark.triangle.fill") -> some View { MeetingRowProblem(text: text, symbol: symbol) }
}

/// Under a found row: where its words are, and the text around them, the words in bold.
private struct FoundSnippet: View {
    let hit: MeetingSearchHit

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.tail)
    }

    private var text: AttributedString {
        var place = AttributedString("\(WindowText.place(of: hit))  ")
        place.font = .caption.weight(.medium)
        let found = FoundText(hit)
        var words = AttributedString(found.text)
        for mark in found.marks {
            guard let range = Range(NSRange(mark), in: words) else { continue }
            words[range].font = .caption.bold()
            words[range].foregroundColor = .primary
        }
        return place + words
    }
}

/// Red words in a row, white on the selected one.
private struct MeetingRowProblem: View {
    @Environment(\.backgroundProminence) private var prominence
    let text: String
    let symbol: String

    var body: some View {
        HStack(spacing: KleothMetrics.spacingXS) {
            Image(systemName: symbol)
                .imageScale(.small)
                .foregroundStyle(prominence == .increased ? .white : KleothPalette.failureTint)
            Text(text)
                .foregroundStyle(prominence == .increased ? .white : KleothPalette.failureText)
                .lineLimit(1)
        }
        .font(.subheadline)
        .help(text)
    }
}

private struct MeetingRowTitle: View {
    @ObservedObject var editor: MeetingTitleEditor
    let old: String
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            MeetingTitleField(editor: editor, text: editor.draft ?? old, old: old, done: done).frame(height: 16)
            if let refusal = editor.refusal {
                Text(refusal)
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// AppKit's own. A `TextField` lost its keys: the list makes a row more than once while it changes, and SwiftUI gave them to
/// the one nobody sees.
private struct MeetingTitleField: NSViewRepresentable {
    let editor: MeetingTitleEditor
    let text: String, old: String
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: text)
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Title")
        field.old = old
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.editor = editor
        context.coordinator.done = done
        if field.stringValue != text { field.stringValue = text }
    }

    final class Field: NSTextField {
        var old = ""
        private var turns = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            turns = 40
            takeKeys()
        }

        /// Once it is in a row that can be seen.
        private func takeKeys() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, let window, currentEditor() == nil else { return }
                turns -= 1
                if visibleRect.width > 0, !isHiddenOrHasHiddenAncestor {
                    window.makeFirstResponder(self)
                    // All of the old title is selected. What was typed since isn't.
                    if stringValue != old { currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0) }
                } else if turns > 0 {
                    takeKeys()
                }
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var editor: MeetingTitleEditor?
        var done: () -> Void = {}

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { editor?.type(field.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                editor?.save()
                if editor?.draft == nil { done() }
            case #selector(NSResponder.cancelOperation(_:)):
                editor?.end()
                done()
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) { MainWindow.shared.titleLostKeys() }
    }
}
