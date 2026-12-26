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
    /// The list holds only what has these words: "Found: launch". Set by Show All in the find panel, and kept from list to list.
    @Published private(set) var search = ""
    /// The answer of the index for `search`; nil until then.
    @Published private(set) var found: Found?
    @Published private(set) var isSearching = false
    @Published private(set) var isOnlyForYou = false
    /// By folder path.
    @Published private(set) var facts: [String: MeetingListFact] = [:]
    @Published private(set) var renaming: RecentMeeting.ID?
    let title = MeetingTitleEditor()
    /// The call whose page stands in the place of a meeting's.
    @Published private(set) var place = CallPlace()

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

    /// A row of the find panel is opened: the meeting's page takes it.
    struct Finding { var meeting: String, hit: PageFind.Hit, words: String }
    let finding = CurrentValueSubject<Finding?, Never>(nil)

    /// Folders with every word, and the best place in each.
    struct Found: Equatable {
        var words: String, folders: Set<String>, hits: [String: MeetingSearchHit] = [:]
    }

    private var controller: RecordingController? { RecordingController.shared }

    private init() {
        titleWatch = title.$typed.filter { $0 == nil }.sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.renaming != nil { self?.renaming = nil } }
        }
    }

    /// The search field is in use: a list that comes now leaves it the keys, and ⌫ with them.
    private func typed(_ text: String, _ before: String) { if wantsKeys, text != before { wantsKeys = false } }

    // MARK: - Links

    func show(_ target: Target) {
        FindPanel.shared.close(givesKeysBack: false)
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
            call(.picked)
        }
        wantsKeys = !isListEmpty
        bringForward()
    }

    /// Opens the window, or brings it to the front.
    func bringForward() { requests &+= 1 }

    func enter(_ new: WindowSection) {
        guard new != section else { return }
        title.leave()
        let old = section
        section = new
        call(.sectionChanged)
        guard new.listsMeetings else { return }
        // The filter belongs to the list it was set over. What was found stays.
        if old.listsMeetings || new != .meetings { isOnlyForYou = false }
        choose()
    }

    func setOnlyForYou(_ isOn: Bool) {
        guard isOn != isOnlyForYou else { return }
        title.leave()
        isOnlyForYou = isOn
        call(.filterChanged)
        choose()
    }

    private func choose() {
        selection.enter(shown: rows.map(\.id))
        choosesAgain = !hasAllFacts
    }

    // MARK: - The running call

    /// The strip over the list was clicked.
    func open(call running: LiveCall) {
        title.leave()
        enter(.meetings)
        call(.opened(running.id, isSaving: running.isSaving))
    }

    /// The call page's folder, where it can be seen.
    var callOnPage: LiveCall.ID? { section == .meetings ? place.folder : nil }

    func callIsSaving(_ id: LiveCall.ID) { call(.saving(id)) }

    /// Saved or failed, and the list was read. The window stays where it is: nothing comes to the front, nothing takes the keys.
    func callEnded(_ id: LiveCall.ID?) {
        call(.ended(id, folderIsThere: id.map { FileManager.default.fileExists(atPath: $0) } ?? false))
        guard place.isLooking else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.controller?.loadRecentMeetings()
            self?.call(.waited)
        }
    }

    private func call(_ event: CallPlace.Event) {
        var next = place
        let step = next.on(event, listed: (controller?.recentMeetings ?? []).map { .init(id: $0.id, path: LiveCall.id($0.directory)) })
        if next != place { place = next }
        // Another list of meetings has its own page: it stays.
        if case .open(let id) = step, section == .meetings || !section.listsMeetings { selection.open(id) }
        LiveCalls.shared.forgetEnded()
    }

    // MARK: - From the find panel

    func meeting(_ id: RecentMeeting.ID) -> RecentMeeting? { controller?.recentMeetings.first { $0.id == id } }

    /// Its row and its page, `hit` in sight. Section, "Found" and filter change only when they hide the row.
    func open(_ id: RecentMeeting.ID, at hit: PageFind.Hit? = nil, words: String = "") {
        title.leave()
        let all = all
        func isShown(_ rows: [ListedMeeting]) -> Bool { rows.contains { $0.id == id } }
        if !section.listsMeetings || !isShown(MeetingList.shown(all, in: section, onlyForYou: false)) { enter(.meetings) }
        if !isShown(MeetingList.shown(all, in: section, onlyForYou: isOnlyForYou)) { isOnlyForYou = false }
        if !isShown(rows(of: all)) { search = "" }
        choosesAgain = false
        finding.value = hit.flatMap { hit in meeting(id).map { Finding(meeting: $0.directory.path, hit: hit, words: words) } }
        selection.open(id)
        call(.picked)
        wantsKeys = true
    }

    func open(dictation id: DictationLogEntry.ID) {
        enter(.dictations)
        if let dictations, !DictationListing.matching(dictations, dictationFilter).contains(where: { $0.id == id }) { dictationFilter = "" }
        selectedDictations = [id]
        openDictation = id
        wantsKeys = true
    }

    func open(recording id: ScreenRecordingItem.ID) {
        enter(.screenRecordings)
        if let recordings = ScreenRecordingController.shared?.recordings,
           !ScreenRecordingListing.matching(recordings, recordingSearch).contains(where: { $0.id == id }) { recordingSearch = "" }
        selectedRecording = id
        wantsKeys = true
    }

    /// Show All: `folders` have every word, so the list is there at once.
    func showFound(_ words: String, _ folders: Set<String>) {
        enter(.meetings)
        isOnlyForYou = false
        found = Found(words: words, folders: folders)
        search = words
        choose()
        wantsKeys = !isListEmpty
    }

    func clearFound() {
        search = ""
        choose()
        wantsKeys = !isListEmpty
    }

    func showDictations(with words: String) {
        enter(.dictations)
        dictationFilter = words
        wantsKeys = true
    }

    func showRecordings(with words: String) {
        enter(.screenRecordings)
        recordingSearch = words
        wantsKeys = true
    }

    /// There is a list to give the keys to.
    var hasList: Bool { !isListEmpty }

    // MARK: - The window

    func opened() {
        isOpen = true
        controller?.loadRecentMeetings()
        wantsKeys = !isListEmpty
        listChanged()
        readDictations()
        if let controller { MeetingFinder.shared.warm(controller.settings.outputDir) }
        FindPanel.shared.windowOpened()
    }

    func closed() {
        isOpen = false
        call(.windowClosed)
        controller?.windowMessage = nil
        FindPanel.shared.windowClosed()
        title.leave()
        reading?.cancel()
        section = .meetings
        selection = MeetingSelection()
        search = ""
        found = nil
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
        MeetingList.matching(MeetingList.shown(all, in: section, onlyForYou: isOnlyForYou), search, found: answer?.folders ?? [])
    }

    /// For the words that are shown now.
    private var answer: Found? { found.flatMap { !search.isEmpty && $0.words == search ? $0 : nil } }
    var hits: [String: MeetingSearchHit] { answer?.hits ?? [:] }

    func pick(_ ids: Set<RecentMeeting.ID>) {
        choosesAgain = false
        selection.pick(ids, shown: rows.map(\.id))
        if !ids.isEmpty { call(.picked) }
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
        call(.listChanged)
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

    /// The rows are there at once: the panel has asked before. This gives each its words.
    func searchFullText() async {
        let words = search
        guard !words.isEmpty else {
            found = nil
            isSearching = false
            return
        }
        guard let controller else { return }
        isSearching = true
        let asked = MeetingSearchOptions(limit: 1_000, hitsPerMeeting: 1, snippetLength: 140, needsEveryTerm: true)
        let answer = await MeetingFinder.shared.search(words, groups: [asked], in: controller.settings.outputDir)
        guard let answer, !Task.isCancelled, words == search else { return }
        let hits = answer.groups[0].results.compactMap { result in result.hits.first.map { (result.id, $0) } }
        found = Found(words: words, folders: answer.withEveryTerm, hits: Dictionary(hits) { first, _ in first })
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
        call(.renamed)
    }

    /// A click elsewhere saves, as in Finder. A row that the list made again lost them to nobody and gets them back.
    func titleLostKeys() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            guard renaming != nil, let window = WindowLayout.shared.window, let now = window.firstResponder as? NSView, !now.isInRow else { return }
            title.leave()
        }
    }

    /// Written before it returns.
    func saveTitlesAtQuit() {
        title.leave()
        MeetingPageModel.shown?.title.leave()
        RecordingController.shared?.writeWaitingTitles(isQuitting: true)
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
