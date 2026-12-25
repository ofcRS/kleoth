import AppKit
import Combine
import KleothCore
import SwiftUI

/// What Kleoth's window shows. It lives as long as the app: a link sets it with no window open.
@MainActor final class MainWindow: ObservableObject {
    static let shared = MainWindow()
    static let id = "kleoth-history"

    enum Target {
        case meetings, meeting(RecentMeeting.ID), dictations, screenRecordings, screenRecording(ScreenRecordingItem.ID)
    }

    /// Counts the links. The menu bar's label opens the window on each.
    @Published private(set) var requests = 0
    @Published private(set) var section = WindowSection.meetings

    // Meetings
    @Published private(set) var selection = MeetingSelection()
    @Published var search = "" { didSet { typed(search, oldValue) } }
    /// The words of `search` in summaries and transcripts; nil until the first answer.
    @Published private(set) var fullText: HistoryFullTextSearch.Results?
    @Published private(set) var isSearching = false
    @Published private(set) var isOnlyForYou = false
    /// By folder path.
    @Published private(set) var facts: [String: MeetingListFact] = [:]
    @Published private(set) var renaming: RecentMeeting.ID?
    let title = MeetingTitleEditor()

    // Dictations: nil until read.
    @Published private(set) var dictations: [DictationLogEntry]?
    @Published var dictationFilter = "" { didSet { typed(dictationFilter, oldValue) } }
    @Published var selectedDictations: Set<DictationLogEntry.ID> = []
    @Published private(set) var openDictation: DictationLogEntry.ID?

    // Screen recordings
    @Published var selectedRecording: ScreenRecordingItem.ID?
    @Published var recordingSearch = "" { didSet { typed(recordingSearch, oldValue) } }

    /// The list takes the keys: at once, or when it is there.
    @Published var wantsKeys = false
    /// After the value and the selection that comes with it are set.
    var keysWanted: some Publisher<Void, Never> { $wantsKeys.filter { $0 }.map { _ in }.receive(on: RunLoop.main) }
    private(set) var isOpen = false
    /// A section or the filter was chosen before the facts were read: choose again then.
    private var choosesAgain = false
    private var hasAllFacts = false
    private let reader = MeetingListFacts()
    private var reading: Task<Void, Never>?
    private var readingDictations: Task<Void, Never>?
    private var titleWatch: AnyCancellable?

    private var controller: RecordingController? { RecordingController.shared }

    private init() {
        titleWatch = title.$draft.filter { $0 == nil }.sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.renaming != nil { self?.renaming = nil } }
        }
    }

    /// The search field is in use: a list that comes now leaves it the keys, and ⌫ with them.
    private func typed(_ text: String, _ before: String) { if wantsKeys, text != before { wantsKeys = false } }

    // MARK: - Links

    func show(_ target: Target) {
        title.leave()
        switch target {
        case .meetings: enter(.meetings)
        case .dictations: enter(.dictations)
        case .screenRecordings: enter(.screenRecordings)
        case .screenRecording(let id):
            enter(.screenRecordings)
            recordingSearch = ""
            selectedRecording = id
        case .meeting(let id):
            enter(.meetings)
            // Its row could be hidden.
            search = ""
            isOnlyForYou = false
            choosesAgain = false
            selection.open(id)
        }
        wantsKeys = !isListEmpty
        requests &+= 1
    }

    func enter(_ new: WindowSection) {
        guard new != section else { return }
        title.leave()
        let old = section
        section = new
        guard new.listsMeetings else { return }
        // Search and filter belong to the list they were set over.
        if old.listsMeetings || new != .meetings {
            search = ""
            isOnlyForYou = false
        }
        choose()
    }

    func setOnlyForYou(_ isOn: Bool) {
        guard isOn != isOnlyForYou else { return }
        title.leave()
        isOnlyForYou = isOn
        choose()
    }

    private func choose() {
        selection.enter(shown: rows.map(\.id))
        choosesAgain = !hasAllFacts
    }

    // MARK: - The window

    func opened() {
        isOpen = true
        controller?.loadRecentMeetings()
        wantsKeys = !isListEmpty
        listChanged()
        readDictations()
        if let controller { HistoryFullTextSearch.warm(root: controller.settings.outputDir) }
    }

    func closed() {
        isOpen = false
        title.leave()
        reading?.cancel()
        section = .meetings
        selection = MeetingSelection()
        search = ""
        fullText = nil
        isSearching = false
        isOnlyForYou = false
        choosesAgain = false
        dictationFilter = ""
        selectedDictations = []
        openDictation = nil
        selectedRecording = nil
        recordingSearch = ""
        // Read again when it opens.
        dictations = nil
    }

    // MARK: - Meetings

    /// All of them, newest first.
    var all: [ListedMeeting] {
        (controller?.recentMeetings ?? []).map { meeting in
            ListedMeeting(
                id: meeting.id, folder: meeting.directory.lastPathComponent, title: meeting.title, started: meeting.startedAt, day: meeting.date,
                isTranscribed: meeting.isProcessed, isWorking: meeting.isTranscribing, facts: facts[meeting.directory.path])
        }
    }

    /// Those the list shows now.
    var rows: [ListedMeeting] { rows(of: all) }

    /// There is no list to give the keys to. One that comes later must not take them.
    private var isListEmpty: Bool {
        switch section {
        case .meetings, .notTranscribed, .repeating: controller?.isFolderReadable == true && rows.isEmpty
        case .dictations: dictations.map { DictationListing.matching($0, dictationFilter).isEmpty } ?? false
        case .screenRecordings: false
        }
    }

    func rows(of all: [ListedMeeting]) -> [ListedMeeting] {
        MeetingList.matching(MeetingList.shown(all, in: section, onlyForYou: isOnlyForYou), search, found: Set(hits.keys))
    }

    /// The answer for what the field holds now.
    var hits: [String: MeetingSearchHit] {
        guard let fullText, !search.isEmpty, fullText.query == search else { return [:] }
        return fullText.hits
    }

    func pick(_ ids: Set<RecentMeeting.ID>) {
        choosesAgain = false
        selection.pick(ids, shown: rows.map(\.id))
        if let renaming, ids != [renaming] { title.leave() }
    }

    /// Read again: one new, gone, renamed, transcribed.
    func listChanged() {
        guard isOpen, let controller, controller.isFolderReadable else { return }
        let all = all
        // Gone, or being worked on: that holds no new title until it is done.
        if let renaming, !all.contains(where: { $0.id == renaming && !$0.isWorking }) { title.leave() }
        leaveEmptySection(all)
        selection.reload(all: all.map(\.id), shown: rows(of: all).map(\.id))
        readFacts()
    }

    /// The sidebar's groups, the open one among them.
    func repeating(_ all: [ListedMeeting]) -> [MeetingList.Repeating] {
        if case .repeating(let key) = section { MeetingList.repeating(all, open: key) } else { MeetingList.repeating(all) }
    }

    private func leaveEmptySection(_ all: [ListedMeeting]) {
        switch section {
        case .notTranscribed where all.allSatisfy(\.isTranscribed): enter(.meetings)
        case .repeating(let key) where hasAllFacts && !repeating(all).contains { $0.id == key }: enter(.meetings)
        default: break
        }
    }

    /// The newest first: they are the ones on screen.
    func readFacts() {
        guard isOpen, let controller else { return }
        reading?.cancel()
        let folders = controller.recentMeetings.map(\.directory), name = controller.userName, waits = hasAllFacts
        reading = Task { [reader] in
            // A list that is read again is often read again at once.
            if waits { try? await Task.sleep(for: .seconds(0.15)) }
            guard !Task.isCancelled else { return }
            if !waits, folders.count > 40 {
                let first = await reader.read(Array(folders.prefix(40)), userName: name)
                guard !Task.isCancelled else { return }
                facts = first
            }
            let read = await reader.read(folders, userName: name)
            guard !Task.isCancelled else { return }
            await reader.forget(allBut: Set(folders.map(\.path)))
            hasAllFacts = true
            if facts != read { facts = read }
            leaveEmptySection(all)
            if choosesAgain {
                choosesAgain = false
                selection.enter(shown: rows.map(\.id))
            }
        }
    }

    /// Title and date are found at once, the rest a moment after the typing stops.
    func searchFullText() async {
        let query = search
        guard query.contains(where: { !$0.isWhitespace }) else {
            fullText = nil
            isSearching = false
            return
        }
        try? await Task.sleep(for: .seconds(0.25))
        guard !Task.isCancelled, let controller else { return }
        isSearching = true
        let results = await HistoryFullTextSearch.search(query, root: controller.settings.outputDir)
        guard let results, !Task.isCancelled, query == search else { return }
        fullText = results
        isSearching = false
    }

    // MARK: - Renaming in the list

    func rename(_ meeting: RecentMeeting) {
        // One being worked on, or without a `meta.json`, can't hold a title yet.
        guard let controller, meeting.hasMetadata, !meeting.isTranscribing else { return }
        title.leave()
        wantsKeys = false
        title.begin(meeting, controller)
        selection.open(meeting.id)
        renaming = meeting.id
    }

    /// A click elsewhere saves, as in Finder. A row that the list made again lost them to nobody and gets them back.
    func titleLostKeys() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            guard renaming != nil, let window = WindowLayout.shared.window, let now = window.firstResponder as? NSView, !now.isInRow else { return }
            title.leave()
        }
    }

    // MARK: - Dictations

    func readDictations() {
        guard isOpen, let dictation = DictationController.shared else { return }
        readingDictations?.cancel()
        readingDictations = Task {
            let read = await dictation.readDictations()
            guard !Task.isCancelled, isOpen else { return }
            if dictations != read { dictations = read }
            let ids = Set(read.map(\.id))
            if !selectedDictations.isSubset(of: ids) { selectedDictations.formIntersection(ids) }
            if let openDictation, !ids.contains(openDictation) { self.openDictation = nil }
        }
    }

    /// Opens a dictation in place, or closes it. Only one is open.
    func toggle(_ dictation: DictationLogEntry.ID) { openDictation = openDictation == dictation ? nil : dictation }
}

private extension NSView {
    var isInRow: Bool { superview.map { $0 is NSTableRowView || $0.isInRow } ?? false }
}
