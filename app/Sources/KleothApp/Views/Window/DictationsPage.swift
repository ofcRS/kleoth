import AppKit
import KleothCore
import SwiftUI

/// All dictations by day, in one column. A click on a row opens it in place.
struct DictationsPage: View {
    @EnvironmentObject private var dictation: DictationController
    @ObservedObject private var main = MainWindow.shared
    /// How the last Try Again of a row ended.
    @State private var notes: [DictationLogEntry.ID: DictationNote] = [:]
    @State private var isNarrow = false

    var body: some View {
        let shown = DictationListing.matching(main.dictations ?? [], main.dictationFilter)
        VStack(spacing: 0) {
            WindowNotices()
                .padding(.horizontal, KleothMetrics.spacingL)
                .frame(maxWidth: DictationRow.widest)
            if !shown.isEmpty {
                DictationsList(rows: rows(shown), selected: main.selectedDictations, retry: retry, controller: dictation).equatable()
            } else if main.dictations == nil {
                Color.clear
            } else if !main.dictationFilter.isEmpty, main.dictations?.isEmpty == false {
                WindowEmpty(WindowText.noDictationFound(main.dictationFilter))
            } else if dictation.isEnabled {
                WindowEmpty(WindowText.noDictations)
            } else {
                WindowEmpty(WindowText.dictationIsOff) { OpenSettingsButton(page: .dictation) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            GeometryReader { box in
                Color.clear.onChange(of: box.size.width < 700, initial: true) { isNarrow = $1 }
            }
        }
        .toolbar {
            WindowHeader(title: WindowText.dictations, count: main.dictations == nil ? nil : shown.count, isOverList: false)
            ToolbarItem { Spacer() }
            ToolbarItem {
                WindowFilterField(prompt: "Filter", text: $main.dictationFilter)
            }
        }
    }

    private func rows(_ shown: [DictationLogEntry]) -> [DictationRowContent] {
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        return DictationListing.days(shown).flatMap { day in
            day.entries.enumerated().map { index, entry in
                DictationRowContent(
                    entry: entry, dayTitle: index == 0 ? day.title : nil, dayDate: index == 0 ? day.date : nil, endsDay: index == day.entries.count - 1,
                    time: entry.date.map(time.string), isOpen: main.openDictation == entry.id, isSelected: main.selectedDictations.contains(entry.id),
                    isBusy: dictation.busyPendingIds.contains(entry.id), hasSound: entry.isPending && dictation.keptAudioURL(for: entry) != nil,
                    note: notes[entry.id], isNarrow: isNarrow)
            }
        }
    }

    private func retry(_ id: DictationLogEntry.ID, onDevice: Bool) {
        notes[id] = nil
        Task {
            switch await dictation.transcribePending(id: id, onDevice: onDevice) {
            case .copied: notes[id] = .copied
            case .failed(let reason): notes[id] = .failed(reason)
            }
        }
    }
}

enum DictationNote: Equatable { case copied, failed(String) }

/// Its own `Equatable` view, as the meetings are.
private struct DictationsList: View, @MainActor Equatable {
    let rows: [DictationRowContent]
    let selected: Set<DictationLogEntry.ID>
    let retry: (DictationLogEntry.ID, _ onDevice: Bool) -> Void
    // Not observed.
    let controller: DictationController

    @State private var clicks = RowClicks()

    static func == (one: Self, other: Self) -> Bool { one.rows == other.rows && one.selected == other.selected }

    var body: some View {
        ScrollViewReader { scroll in
            list
                .onAppear { DispatchQueue.main.async { show(scroll) } }
                .onReceive(MainWindow.shared.keysWanted) { show(scroll) }
        }
    }

    /// Brings the open one into sight.
    private func show(_ scroll: ScrollViewProxy) {
        if let id = MainWindow.shared.openDictation, rows.contains(where: { $0.id == id }) { scroll.scrollTo(id) }
    }

    private var list: some View {
        List(selection: Binding(get: { selected }, set: { MainWindow.shared.selectedDictations = $0 })) {
            ForEach(rows) { row in
                DictationRow(content: row, retry: retry)
                    .equatable()
                    .listRowSeparator(.hidden, edges: .top)
                    .listRowSeparator(row.endsDay ? .visible : .hidden, edges: .bottom)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: DictationLogEntry.ID.self) { menu(for: $0) }
        .onDeleteCommand { delete(selected) }
        .onCopyCommand {
            let text = rows.filter { selected.contains($0.id) && !$0.entry.isPending }.map { DictationListing.text($0.entry) }.joined(separator: "\n\n")
            return text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
        }
        .onKeyPress(.space) {
            guard selected.count == 1, let id = selected.first else { return .ignored }
            MainWindow.shared.toggle(id)
            return .handled
        }
        .background(ListMarker { [clicks, rows] table in
            // The row draws its own highlight, beside the day.
            table.selectionHighlightStyle = .none
            clicks.ids = rows.map(\.id)
            table.target = clicks
            table.action = #selector(RowClicks.clicked)
        })
    }

    @ViewBuilder private func menu(for ids: Set<DictationLogEntry.ID>) -> some View {
        let chosen = rows.filter { ids.contains($0.id) }.map(\.entry)
        if !chosen.isEmpty {
            if chosen.count == 1, !chosen[0].isPending {
                Button("Copy") { Clipboard.copy(DictationListing.text(chosen[0])) }
                if let heard = DictationListing.heard(chosen[0]) { Button("Copy What Was Heard") { Clipboard.copy(heard) } }
                if let replaced = chosen[0].replacedText, !replaced.isEmpty { Button("Copy Replaced Text") { Clipboard.copy(replaced) } }
            }
            Button("Show Day File in Finder") {
                let files = chosen.compactMap(\.date).map { controller.logStore.dayFileURL(named: DictationLogStore.dayFileName(for: $0)) }
                NSWorkspace.shared.activateFileViewerSelecting(Array(Set(files)))
            }
            if chosen.count == 1, chosen[0].isPending, let sound = controller.keptAudioURL(for: chosen[0]) {
                Button("Show Audio in Finder") { NSWorkspace.shared.activateFileViewerSelecting([sound]) }
            }
            Divider()
            Button(role: .destructive) { delete(ids) } label: {
                Label(chosen.count > 1 ? "Delete \(chosen.count) Dictations…" : "Delete…", systemImage: "trash")
            }
            .disabled(!ids.isDisjoint(with: controller.busyPendingIds))
        }
    }

    /// Only those shown: the filter leaves hidden ones selected, and they would be gone for good.
    private func delete(_ ids: Set<DictationLogEntry.ID>) {
        let ids = ids.intersection(rows.map(\.id))
        // Its sound is in use.
        guard !ids.isEmpty, ids.isDisjoint(with: controller.busyPendingIds) else { return NSSound.beep() }
        WindowQuestions.shared.dictations = ids
    }
}

/// A click on a row, also on the selected one. AppKit sends it for no key, and SwiftUI has no way to tell the two apart.
@MainActor private final class RowClicks: NSObject {
    var ids: [DictationLogEntry.ID] = []

    @objc func clicked(_ table: NSTableView) {
        let row = table.clickedRow, event = NSApp.currentEvent
        guard table.numberOfRows == ids.count, ids.indices.contains(row), event?.type != .leftMouseUp || event?.clickCount == 1,
              event?.modifierFlags.isDisjoint(with: [.command, .shift, .control]) ?? true else { return }
        MainWindow.shared.toggle(ids[row])
    }
}

@MainActor enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
