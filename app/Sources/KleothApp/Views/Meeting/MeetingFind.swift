import AppKit
import KleothCore
import SwiftUI

/// The marks on a page. Watched by the texts, never by the page: that would lay the whole transcript out again.
@MainActor final class PageMarks: ObservableObject {
    /// For every text but the transcript's.
    @Published fileprivate(set) var found: PageFind?
    /// The transcript's, by block and turn.
    @Published private(set) var blocks: [Int: [Int: [PageFind.Mark]]] = [:]
    /// Show All of the overview.
    @Published var showsWholeOverview = false
    weak var scroll: MeetingPageScroll?
    private var marking: Task<Void, Never>?

    /// A few blocks at a time, the one with the current match first: an hour with 400 marks at once would stop the window for 0.5 s.
    fileprivate func show(_ new: PageFind?, turns: Int) {
        if found != new { found = new }
        marking?.cancel()
        let all = TranscriptBlocks(turns: turns)
        let wanted = Dictionary(grouping: new?.turns ?? [:]) { $0.key / TranscriptBlocks.size }.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key, $0.value) }) }
        let changed = Set(wanted.keys).union(blocks.keys).filter { wanted[$0] != blocks[$0] }
        var current: Int?
        if case .turn(let turn)? = new?.currentMatch?.place { current = turn }
        let steps = all.marking(changed, around: current)
        guard let first = steps.first else { return }
        set(first, wanted)
        guard steps.count > 1 else { return }
        marking = Task {
            for step in steps.dropFirst() {
                try? await Task.sleep(for: .seconds(0.05))
                guard !Task.isCancelled else { return }
                set(step, wanted)
            }
        }
    }

    private func set(_ step: [Int], _ wanted: [Int: [Int: [PageFind.Mark]]]) {
        var new = blocks
        for block in step { new[block] = wanted[block] }
        blocks = new
    }

    // MARK: - Texts

    /// Behind the text with the current match, for the page to go there.
    @ViewBuilder func marker(at place: PageFind.Place) -> some View {
        let id = MeetingFind.id(place)
        if let scroll, let current = found?.currentMatch?.place ?? found?.opened, MeetingFind.id(current) == id {
            MeetingPageMarker(part: .held, scroll: scroll, id: id)
        }
    }

    func text(_ text: String, at place: PageFind.Place) -> AttributedString { .marked(text, found?.marks(at: place, in: text) ?? []) }

    /// The overview's first paragraph, without the others under it.
    func first(_ first: String, of whole: String) -> AttributedString {
        .marked(first, (found?.marks(at: .overview, in: whole) ?? []).filter { $0.range.upperBound <= first.utf16.count })
    }
}

/// Finding on a page: the words, the matches, and which one the page is at. What it marks is never logged.
@MainActor final class MeetingFind: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var text = ""
    @Published private(set) var found: PageFind? { didSet { page?.findChanged() } }
    /// 0: the bar's field leaves the keys where they are. Another number: it takes them.
    @Published private(set) var focus = 0

    let marks = PageMarks()
    weak var page: MeetingPageModel? { didSet { marks.scroll = page?.scroll } }
    /// As the page shows them. Set as it is drawn.
    var title = ""
    var userNames: Set<String> = []

    /// Opened from the find panel: it waits for the transcript.
    private var hit: PageFind.Hit?
    private var start = PageFind.Start.first(fromTurn: nil)
    private var asking: Task<Void, Never>?
    /// The page goes to the match once it is found: also when it is read again before that.
    private var goes = false
    private var timesByHand = 0

    /// "3 of 7", "Not found", or nothing.
    var count: String? {
        guard let found else { return nil }
        guard let current = found.current else { return found.matches.isEmpty ? MeetingText.notFound : nil }
        return MeetingText.match(current + 1, of: found.matches.count)
    }
    var hasMatches: Bool { isOn && found?.matches.isEmpty == false }

    // MARK: - On and off

    /// ⌘F. Again: its words are selected.
    func begin() {
        guard let page else { return }
        if !isOn {
            isOn = true
            start = .first(fromTurn: page.topTurn)
            if text.isEmpty { text = MainWindow.shared.search }
            search(goes: true)
        }
        focus += 1
    }

    func open(_ hit: PageFind.Hit, words: String) {
        isOn = true
        focus = 0
        text = words
        self.hit = hit
        timesByHand = page?.scroll.timesByHand ?? 0
        contentChanged()
    }

    /// The words stay for the next ⌘F.
    func close() {
        guard isOn else { return }
        isOn = false
        hit = nil
        goes = false
        asking?.cancel()
        found = nil
        marks.show(nil, turns: page?.turns ?? 0)
    }

    // MARK: - Words and matches

    func type(_ text: String) {
        self.text = text
        hit = nil
        // From where the page was when the typing began.
        if case .first = start {} else { start = .first(fromTurn: page?.topTurn) }
        search(goes: true)
    }

    /// Something of the page was read again, or for the first time. `goes`: the page was still on its way to a match.
    func contentChanged(goes: Bool = false) {
        guard isOn, let page else { return }
        if let hit {
            // Its turn is looked for once the transcript is there, or known to be missing.
            let isRead = page.transcript != nil
            guard isRead || hit.kind != .transcript else { return }
            start = .hit(hit)
            if isRead { self.hit = nil }
            search(goes: page.scroll.timesByHand == timesByHand)
        } else {
            if let found { start = .keep(found.currentMatch) }
            search(goes: goes)
        }
    }

    private func search(goes: Bool) {
        asking?.cancel()
        guard let page else { return }
        if goes, !self.goes {
            self.goes = true
            timesByHand = page.scroll.timesByHand
        }
        let words = text, start = start
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return show(nil) }
        let title = title, summary = page.content.summary.value, checks = page.content.checks, transcript = page.transcript?.value, names = userNames
        asking = Task { [weak self] in
            let new = await Task.detached(priority: .userInitiated) {
                PageFind(PageFind.parts(title: title, summary: summary, checks: checks, transcript: transcript, userNames: names),
                         marks: SearchMarks(words), start: start)
            }.value
            guard !Task.isCancelled else { return }
            self?.show(new)
        }
    }

    private func show(_ new: PageFind?) {
        let goes = goes && page?.scroll.timesByHand == timesByHand
        self.goes = false
        found = new
        marks.show(new, turns: page?.turns ?? 0)
        if goes, let new, let place = new.currentMatch?.place ?? new.opened { page?.go(to: place, new.currentMatch?.range, isAnimated: false) }
    }

    /// Around the ends.
    func step(_ by: Int) {
        guard hasMatches, var new = found else { return }
        new.step(by)
        found = new
        marks.show(new, turns: page?.turns ?? 0)
        guard let match = new.currentMatch else { return }
        page?.go(to: match.place, match.range, isAnimated: true)
        VoiceOver.say([count, page.flatMap { $0.line(at: match.place) }].compactMap { $0 }.joined(separator: ". "))
    }

    func press(_ key: FindField.Key) {
        switch key {
        case .enter: step(1)
        case .shiftEnter: step(-1)
        case .escape: page?.closeFind()
        case .up, .down: break
        }
    }

    static func id(_ place: PageFind.Place) -> String {
        switch place {
        case .turn(let turn): MeetingTranscriptSection.turnID(turn)
        // Beside the task.
        case .owner(let task), .due(let task): id(.task(task))
        default: "find-\(place)"
        }
    }
}

/// For the menu: what ⌘F and ⌘G can do now.
@MainActor final class PageCommands: ObservableObject {
    static let shared = PageCommands()
    @Published fileprivate(set) var hasPage = false
    @Published fileprivate(set) var hasMatches = false

    func update() {
        let find = MeetingPageModel.shown?.find
        if hasPage != (find != nil) { hasPage = find != nil }
        let matches = find?.hasMatches ?? false
        if hasMatches != matches { hasMatches = matches }
    }

    /// Not from Settings, whose window is in front.
    private var find: MeetingFind? {
        guard DemoMode.isOn || WindowLayout.shared.window?.isKeyWindow == true || FindPanel.shared.isOpen else { return nil }
        return MeetingPageModel.shown?.find
    }

    func begin() { find?.begin() }
    func step(_ by: Int) { find?.step(by) }
}

/// The field, "3 of 7", ↑ ↓ and ✕, in the place of the slim bar.
struct MeetingFindBar: View {
    @ObservedObject var find: MeetingFind
    @ObservedObject var bar: MeetingBarModel

    var body: some View {
        if find.isOn {
            HStack(spacing: KleothMetrics.spacingS) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                FindField(prompt: MeetingText.findOnPage, size: 13, text: find.text, focus: find.focus, type: find.type, press: find.press)
                if let count = find.count {
                    Text(count).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                Group {
                    button("chevron.up", MeetingText.previousMatch) { find.step(-1) }.disabled(!find.hasMatches)
                    button("chevron.down", MeetingText.nextMatch) { find.step(1) }.disabled(!find.hasMatches)
                    button("xmark", MeetingText.closeFind) { find.page?.closeFind() }
                }
            }
            .font(.system(size: 13))
            .padding(.leading, KleothMetrics.spacingM)
            .padding(.trailing, KleothMetrics.spacingS)
            .frame(height: 32)
            .frame(width: min(max(bar.maxWidth, 180), 340))
            // A surface of its own: it can lie on a cover.
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay { Capsule().strokeBorder(Color(nsColor: .separatorColor)) }
            .padding(.leading, KleothMetrics.spacingL)
            .accessibilityElement(children: .contain)
        }
    }

    private func button(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.borderless)
            .help(name)
            .accessibilityLabel(name)
    }
}
