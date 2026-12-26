import AppKit
import Combine
import KeyboardShortcuts
import KleothCore
import SwiftUI

/// ⌘K: a field and what it finds, over the whole window. What is found and chosen is `FindPanelState`.
@MainActor final class FindPanel: ObservableObject {
    static let shared = FindPanel()

    @Published private(set) var state = FindPanelState()
    /// As typed. It stays for the next time, until the window closes.
    @Published private(set) var text = ""
    @Published private(set) var isOpen = false
    /// The field takes the keys at another number.
    @Published private(set) var focus = 1
    /// For the `window` script: the other way to lie over the window.
    static var usesChildWindow = false

    private var layer: NSView?
    private(set) var child: NSWindow?
    /// What had the keys. While a field is edited that is not the window's first responder but the field behind it.
    private weak var control: NSView?
    private var opensWithWindow = false
    private var asking: Task<Void, Never>?
    private var lists = FindPanelLists()
    private var listing: Task<Void, Never>?
    private var watches: [AnyCancellable] = []
    private var isRefreshing = false
    private var facts = FindPanelState.Facts()

    private init() {}

    // MARK: - Open and closed

    func toggle() {
        if isOpen { return close() }
        guard let window = WindowLayout.shared.window, MainWindow.shared.isOpen else {
            opensWithWindow = true
            return MainWindow.shared.bringForward()
        }
        // From Settings.
        if !DemoMode.isOn, !window.isKeyWindow { MainWindow.shared.bringForward() }
        open(in: window)
    }

    /// The window is there: ⌘K was pressed before.
    func windowOpened() {
        guard opensWithWindow else { return }
        opensWithWindow = false
        Task {
            // Its place in the window comes a moment later.
            for _ in 0..<40 where WindowLayout.shared.window == nil { try? await Task.sleep(for: .seconds(0.05)) }
            if let window = WindowLayout.shared.window { open(in: window) }
        }
    }

    func windowClosed() {
        close(givesKeysBack: false)
        text = ""
        state = FindPanelState()
        lists = FindPanelLists()
        opensWithWindow = false
    }

    private func open(in window: NSWindow) {
        // A question comes first.
        guard !isOpen, window.attachedSheet == nil else { return }
        control = (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : $0 } ?? window.firstResponder as? NSView
        MainWindow.shared.title.leave()
        MainWindow.shared.wantsKeys = false
        isOpen = true
        refresh(isNew: true)
        watch(window)
        let host = Host(rootView: FindPanelView())
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.autoresizingMask = [.width, .height]
        layer = host
        if Self.usesChildWindow || !lies(host, over: window) { lay(host, inChildOf: window) }
        say()
    }

    /// Over the title bar too, so on the window's frame. Where the frame puts it isn't promised: the panel has to be what a click finds.
    private func lies(_ host: NSView, over window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview else { return false }
        host.frame = frame.bounds
        frame.addSubview(host, positioned: .above, relativeTo: nil)
        frame.layoutSubtreeIfNeeded()
        let field = CGPoint(x: frame.bounds.midX, y: frame.isFlipped ? 81 : frame.bounds.maxY - 81)
        let hit = frame.hitTest(frame.superview.map { frame.convert(field, to: $0) } ?? field)
        if let hit, hit === host || hit.isDescendant(of: host) { return true }
        host.removeFromSuperview()
        return false
    }

    private func lay(_ host: NSView, inChildOf window: NSWindow) {
        let child = Child(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.isOpaque = false
        child.backgroundColor = .clear
        child.appearance = window.effectiveAppearance
        child.level = window.level
        child.collectionBehavior = window.collectionBehavior
        child.contentView = host
        child.setFrame(window.frame, display: true)
        window.addChildWindow(child, ordered: .above)
        self.child = child
        if window.isKeyWindow, !DemoMode.isOn { child.makeKey() }
        focus += 1
    }

    func close(givesKeysBack: Bool = true) {
        guard isOpen else { return }
        // First: whoever gets the keys isn't taken for somebody who takes them away.
        isOpen = false
        asking?.cancel()
        listing?.cancel()
        watches = []
        let window = WindowLayout.shared.window
        layer?.removeFromSuperview()
        layer = nil
        if let child {
            let hadKeys = child.isKeyWindow
            window?.removeChildWindow(child)
            child.orderOut(nil)
            self.child = nil
            if hadKeys { window?.makeKey() }
        }
        guard givesKeysBack, let window else { return }
        if let control, control.window === window, window.makeFirstResponder(control) { return }
        if MainWindow.shared.hasList { MainWindow.shared.wantsKeys = true } else { MeetingPageModel.shown?.takeKeys() }
    }

    /// Somebody else in Kleoth has the keys now, and keeps them. Another app in front changes nothing.
    fileprivate func lostKeys() { close(givesKeysBack: false) }

    // MARK: - What it knows

    private func watch(_ window: NSWindow) {
        let changes: [ObservableObjectPublisher?] = [
            MainWindow.shared.objectWillChange, RecordingController.shared?.objectWillChange, ScreenRecordingController.shared?.objectWillChange,
        ]
        watches = changes.compactMap { $0 }.map { $0.sink { [weak self] in MainActor.assumeIsolated { self?.refreshSoon() } } }
        watches.append(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, let key = NSApp.keyWindow, key !== window, key !== self.child else { return }
                self.lostKeys()
            }
        })
        watches.append(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: window).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.child?.setFrame(window.frame, display: true) }
        })
    }

    private func refreshSoon() {
        guard !isRefreshing else { return }
        isRefreshing = true
        DispatchQueue.main.async { [self] in
            isRefreshing = false
            if isOpen { refresh() }
        }
    }

    private func refresh(isNew: Bool = false) {
        let main = MainWindow.shared, controller = RecordingController.shared
        let isReadable = controller?.isFolderReadable != false
        let new = FindPanelState.Facts(
            meetings: isReadable ? main.all : [], dictations: main.dictations ?? [], recordings: ScreenRecordingController.shared?.recordings ?? [],
            action: controller.flatMap { $0.isRecording ? .stop : $0.isSavingMeeting ? nil : .record },
            unreadable: isReadable ? nil : controller.map { ($0.settings.outputDir.path as NSString).abbreviatingWithTildeInPath })
        guard isNew || new != facts else { return }
        // Only what the index has too: a job that moves on isn't a new list.
        func names(_ facts: FindPanelState.Facts) -> [String] { facts.meetings.flatMap { [$0.folder, $0.title, "\($0.isTranscribed)"] } }
        let areOthers = isNew || names(new) != names(facts)
        facts = new
        change { $0.update(new) }
        list()
        if areOthers, !state.words.isEmpty { ask() }
    }

    private func change(_ change: (inout FindPanelState) -> Void) {
        let before = state.chosen
        change(&state)
        if state.chosen != before { say() }
    }

    // MARK: - Keys and clicks

    func type(_ text: String) {
        self.text = text
        var asks = false
        let before = state.words
        change { asks = $0.type(text) }
        if asks { ask() } else if state.words != before { asking?.cancel() }
        list()
    }

    /// Looks through the dictations and screen recordings, beside the main thread. With nothing typed it only reads them.
    private func list() {
        let words = state.words, facts = facts, lists = lists
        guard words.isEmpty || state.wantsLists else { return }
        listing?.cancel()
        listing = Task {
            guard !words.isEmpty else { return await lists.prepare(facts.dictations, facts.recordings) }
            guard let found = await lists.find(words, in: facts.dictations, facts.recordings), !Task.isCancelled else { return }
            change { $0.listed(found, for: words) }
        }
    }

    private func ask() {
        asking?.cancel()
        guard let root = RecordingController.shared?.settings.outputDir else { return }
        let words = state.words
        asking = Task {
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled, let found = await MeetingFinder.shared.search(words, groups: FindPanelState.asks, in: root), !Task.isCancelled else { return }
            state.answered(found, for: words)
            announce(WindowText.results(state.rows.filter { $0.group != .actions }.count))
            say()
        }
    }

    func press(_ key: FindField.Key) {
        switch key {
        case .up: change { $0.move(-1) }
        case .down: change { $0.move(1) }
        case .enter, .shiftEnter:
            guard let row = state.chosenRow else { return }
            enteredAt = ProcessInfo.processInfo.systemUptime
            open(row)
        case .escape: close()
        }
    }

    private var enteredAt = -Double.infinity

    /// Return is held, or pressed twice: the second one comes to the list, where it renames.
    var isSameReturn: Bool {
        let event = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil }
        return event?.isARepeat == true || (event?.timestamp ?? ProcessInfo.processInfo.systemUptime) - enteredAt < 1
    }

    func open(_ row: FindPanelState.Row) {
        let main = MainWindow.shared
        switch row.target {
        case .meeting(let id), .hit(let id, _):
            guard let meeting = main.meeting(id) else { return }
            guard FileManager.default.fileExists(atPath: meeting.directory.path) else {
                // Its row goes when the list was read.
                RecordingController.shared?.loadRecentMeetings()
                return
            }
            close(givesKeysBack: false)
            if case .hit(_, let hit) = row.target { main.open(id, at: hit, words: state.words) } else { main.open(id) }
        case .dictation(let id):
            close(givesKeysBack: false)
            main.open(dictation: id)
        case .recording(let id):
            close(givesKeysBack: false)
            main.open(recording: id)
        case .record:
            close()
            Task { await RecordingController.shared?.start() }
        case .stop:
            close()
            Task { await RecordingController.shared?.stop() }
        }
    }

    func showAll(_ all: FindPanelState.ShowAll) {
        let words = state.words, folders = state.withEveryWord
        close(givesKeysBack: false)
        switch all {
        case .meetings: MainWindow.shared.showFound(words, folders)
        case .dictations: MainWindow.shared.showDictations(with: words)
        case .recordings: MainWindow.shared.showRecordings(with: words)
        }
    }

    // MARK: - VoiceOver

    /// The field keeps the keys, so the chosen row is said.
    private func say() { if let spoken = state.spoken { announce(spoken) } }

    private func announce(_ text: String) {
        guard isOpen, NSWorkspace.shared.isVoiceOverEnabled, let window = child ?? WindowLayout.shared.window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: -

    private final class Host: NSHostingView<FindPanelView> {
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
    }

    private final class Child: NSWindow {
        override var canBecomeKey: Bool { true }
    }
}

struct FindPanelView: View {
    @ObservedObject private var panel = FindPanel.shared
    @ObservedObject private var finder = MeetingFinder.shared

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .top) {
                Color.black.opacity(0.2)
                    .contentShape(Rectangle())
                    .onTapGesture { panel.close() }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    field
                    Divider()
                    results(height: max(120, box.size.height - 200))
                    Divider()
                    keys
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(Self.shape)
                .overlay { Self.shape.strokeBorder(Color(nsColor: .separatorColor)) }
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
                .frame(width: min(720, box.size.width - 80))
                .padding(.top, 56)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    private var field: some View {
        HStack(spacing: KleothMetrics.spacingM) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16))
                .accessibilityHidden(true)
            FindField(prompt: WindowText.searchEverything, size: 20, text: panel.text, focus: panel.focus, type: panel.type, press: panel.press,
                      lostKeys: panel.lostKeys)
        }
        .padding(.horizontal, 18)
        .frame(height: 50)
    }

    private func results(height: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let note { NoteLine(text: note, isBusy: false) }
                    if panel.state.isWaiting, finder.isReading { NoteLine(text: WindowText.readingMeetings, isBusy: true) }
                    ForEach(panel.state.sections) { section in
                        if section.id != panel.state.sections.first?.id { Divider().padding(.vertical, 6) }
                        header(section)
                        ForEach(section.rows) { row in
                            FindRow(row: row, isChosen: row.id == panel.state.chosen).equatable().id(row.id)
                        }
                    }
                }
                .padding(.horizontal, KleothMetrics.spacingS)
                .padding(.vertical, KleothMetrics.spacingS)
                .id("top")
            }
            .frame(maxHeight: height)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: panel.state.chosen) { _, chosen in
                // The first one with its group's name.
                if let chosen { chosen == panel.state.rows.first?.id ? scroll.scrollTo("top", anchor: .top) : scroll.scrollTo(chosen) }
            }
            .onChange(of: panel.state.words) { scroll.scrollTo("top", anchor: .top) }
        }
    }

    private var note: String? {
        switch panel.state.note {
        case .nothingFound(let words): WindowText.nothingFound(words)
        case .unreadable(let folder): WindowText.folderUnreadable(folder)
        case nil: nil
        }
    }

    private func header(_ section: FindPanelState.Section) -> some View {
        HStack {
            Text(WindowText.group(section.id))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let all = section.showAll {
                Button(WindowText.showAll(all)) { panel.showAll(all) }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, KleothMetrics.spacingXS)
    }

    private var keys: some View {
        HStack {
            Text(panel.state.chosenRow.map { WindowText.returnDoes($0.target) } ?? "")
            Spacer()
            Text(WindowText.panelKeys)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(height: 34)
    }

    private struct NoteLine: View {
        let text: String
        let isBusy: Bool

        var body: some View {
            HStack(spacing: KleothMetrics.spacingS) {
                if isBusy { ProgressView().controlSize(.small) }
                Text(text).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
    }
}

private struct FindRow: View, @MainActor Equatable {
    let row: FindPanelState.Row
    let isChosen: Bool

    static func == (one: Self, other: Self) -> Bool { one.row == other.row && one.isChosen == other.isChosen }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingM) {
            start
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.text.marked)
                    .fontWeight(row.isTitle ? .semibold : .regular)
                if let line = row.line {
                    Text(line.marked)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let end {
                Text(end)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background { if isChosen { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.15)) } }
        .contentShape(Rectangle())
        .onTapGesture { FindPanel.shared.open(row) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.text.text, row.line?.text, row.day, row.time].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { FindPanel.shared.open(row) }
    }

    @ViewBuilder private var start: some View {
        switch row.target {
        case .record: Image(systemName: "record.circle")
        case .stop: Image(systemName: "stop.circle")
        default: Text(row.time ?? "")
        }
    }

    private var end: String? {
        guard row.group == .actions else { return row.day }
        return KeyboardShortcuts.getShortcut(for: .toggleRecording).map { "\($0)" }
    }
}
