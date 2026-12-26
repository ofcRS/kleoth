import AppKit
import KeyboardShortcuts
import KleothCapture
import KleothCore
import SwiftUI

/// The page of a running call, in the place of a meeting's.
struct CallPage: View {
    @ObservedObject private var live = LiveCalls.shared
    let id: LiveCall.ID
    let isElsewhere: Bool
    let stop: () -> Void

    var body: some View {
        if let call = live.call(id) {
            CallPageContent(call: call, isElsewhere: isElsewhere, stop: stop)
                // Everything is closed again in the next call: its screen may be shared.
                .id(call.id)
        } else {
            NoPage()
        }
    }
}

private struct CallPageContent: View {
    @EnvironmentObject private var controller: RecordingController
    let call: LiveCall
    let isElsewhere: Bool
    let stop: () -> Void
    /// The window can be seen, and it shows this page. SwiftUI keeps the page in the window when another section stands over it.
    @State private var isWindowSeen = false
    @State private var isShown = false
    private var isSeen: Bool { isWindowSeen && isShown }
    /// This page for the meter.
    @State private var reader = UUID()
    @State private var microphone: String?
    @State private var lastTime: LastTime?
    @State private var lookedFor: CalendarEventFacts?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                    Text(call.title)
                        .font(KleothFont.pageTitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(call.line)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                time.frame(minHeight: 53)
                if !call.isSaving { CallSides(microphone: microphone, app: call.app) }
                CallChecks(folder: call.folder, isSaving: call.isSaving)
                if let lastTime { CallLastTime(lastTime: lastTime) }
            }
            .frame(maxWidth: MeetingPageMetrics.column, alignment: .leading)
            .padding(.horizontal, MeetingPageMetrics.sidePadding)
            // The title stands where the meeting's will.
            .padding(.bottom, KleothMetrics.spacingXL)
            .frame(maxWidth: .infinity)
        }
        .background(SeenHook { isWindowSeen = $0 })
        // Without the window's title the buttons would move to the left.
        .toolbar { ToolbarItem { Spacer() } }
        .onChange(of: isSeen && !call.isSaving, initial: true) { CallMeter.shared.run($1, for: reader) { controller.meetingLevels } }
        .onAppear { isShown = true }
        .onDisappear {
            isShown = false
            CallMeter.shared.run(false, for: reader) { .zero }
        }
        .task(id: isSeen) {
            while isSeen, !Task.isCancelled {
                LiveCalls.shared.refresh(call.id)
                let name = await LiveCalls.shared.microphone(of: call.id)
                if let name = CallPageDemo.now?.microphone ?? name, name != microphone { microphone = name }
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .task(id: Looking(isSeen: isSeen, event: call.event)) {
            if let demo = CallPageDemo.now { lastTime = demo.lastTime }
            guard isSeen, !DemoMode.isOn, call.event != nil, call.event != lookedFor else { return }
            let call = call, folder = controller.settings.outputDir
            let found = await Task.detached(priority: .utility) { LastTime.find(for: call, in: folder) }.value
            guard !Task.isCancelled else { return }
            lookedFor = call.event
            lastTime = found
        }
    }

    private struct Looking: Equatable { var isSeen: Bool, event: CalendarEventFacts? }

    @ViewBuilder private var time: some View {
        if isElsewhere {
            HStack(spacing: KleothMetrics.spacingM) {
                Text(MeetingText.savedIn(call.folder.deletingLastPathComponent().lastPathComponent))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([call.folder]) }
            }
        } else if call.isSaving {
            Text(MeetingText.saving).font(.system(size: 28, weight: .semibold))
        } else {
            HStack {
                ElapsedClock(since: call.since, isRunning: isSeen).font(.system(size: 44, weight: .semibold))
                Spacer(minLength: KleothMetrics.spacingM)
                Button(action: stop) { Label(MenuText.stop, systemImage: "stop.fill") }
                    .kleothProminentButton()
                    .tint(KleothPalette.recordingTint)
                    .controlSize(.extraLarge)
                    .accessibilityLabel(MeetingText.stopRecording)
            }
        }
    }
}

/// What a demo launch shows in the place of a recorder.
struct CallPageDemo {
    @MainActor static var now: CallPageDemo?
    var levels: (Int) -> AudioLevels = { _ in .zero }
    /// Readings taken before the page opens.
    var before = 0
    /// Nil: as it is. A demo's window lies below the desktop picture, where nobody sees it.
    var isSeen: Bool?
    var microphone: String?
    var lastTime: LastTime?
    var readiness = FeatureReadiness.off
}

// MARK: - The two sides

/// Reads both levels ten times a second while the page can be seen. Only the bars watch it, not the page.
@MainActor final class CallMeter: ObservableObject {
    static let shared = CallMeter()

    /// What changes seldom.
    @MainActor final class Sound: ObservableObject {
        @Published fileprivate(set) var you = false
        @Published fileprivate(set) var them = false
        @Published fileprivate(set) var isSilent = false
    }

    @Published private(set) var you = CallLevels()
    @Published private(set) var them = CallLevels()
    let sound = Sound()
    /// How often it has read. For the demo's checks.
    private(set) var ticks = 0
    private var reading: Task<Void, Never>?
    private var reader: UUID?

    private init() {}

    /// A page can go after the next one has come: only the one that reads can end it.
    func run(_ isOn: Bool, for id: UUID, _ levels: @escaping @MainActor () -> AudioLevels) {
        guard isOn ? reader != id : reader == id else { return }
        reading?.cancel()
        reading = nil
        reader = isOn ? id : nil
        guard isOn else {
            you.pause()
            them.pause()
            tell()
            return
        }
        you = CallLevels()
        them = CallLevels()
        for index in 0..<(CallPageDemo.now?.before ?? 0) { add(CallPageDemo.now?.levels(index) ?? .zero) }
        tell()
        reading = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                add(CallPageDemo.now.map { $0.levels($0.before + self.ticks) } ?? levels())
                ticks += 1
                tell()
                try? await Task.sleep(for: .seconds(1 / Double(CallLevels.readingsPerSecond)), tolerance: .milliseconds(20))
            }
        }
    }

    private func add(_ now: AudioLevels) {
        you.add(Double(now.mic))
        them.add(Double(now.system))
    }

    private func tell() {
        if sound.you != you.hasSound { sound.you = you.hasSound }
        if sound.them != them.hasSound { sound.them = them.hasSound }
        if sound.isSilent != you.isSilent { sound.isSilent = you.isSilent }
    }
}

private struct CallSides: View {
    @ObservedObject private var sound = CallMeter.shared.sound
    let microphone: String?, app: String?

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            side(MeetingText.you, microphone, sound.you) { $0.you }
            if sound.isSilent {
                KleothStatusLabel(MeetingText.noMicrophoneSound, systemImage: "exclamationmark.triangle.fill", tone: .pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
            side(MeetingText.them, app ?? MeetingText.macSound, sound.them) { $0.them }
        }
    }

    private func side(_ name: String, _ device: String?, _ hasSound: Bool, _ levels: @escaping (CallMeter) -> CallLevels) -> some View {
        HStack(spacing: KleothMetrics.spacingM) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(.semibold)
                Text(device ?? " ")
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 170, alignment: .leading)
            CallBars(levels: levels)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeetingText.level(name, device: device, hasSound: hasSound))
    }
}

/// Never animated, so Reduce Motion changes nothing.
private struct CallBars: View {
    @ObservedObject private var meter = CallMeter.shared
    let levels: (CallMeter) -> CallLevels

    var body: some View {
        let bars = levels(meter).bars
        Canvas { context, size in
            let step = size.width / CGFloat(bars.count), width = min(3, max(1.5, step * 0.5))
            var older = Path(), newest = Path()
            for (index, level) in bars.enumerated() {
                let height = max(2, CGFloat(level) * size.height)
                let bar = CGRect(x: CGFloat(index) * step + (step - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                let corner = CGSize(width: width / 2, height: width / 2)
                if index < bars.count - CallLevels.readingsPerSecond { older.addRoundedRect(in: bar, cornerSize: corner) } else { newest.addRoundedRect(in: bar, cornerSize: corner) }
            }
            context.fill(older, with: .style(.tertiary))
            context.fill(newest, with: .style(.primary))
        }
        .frame(height: 28)
    }
}

/// Says whether somebody can see the view: its window is open and not all covered.
private struct SeenHook: NSViewRepresentable {
    let changed: (Bool) -> Void

    init(_ changed: @escaping (Bool) -> Void) { self.changed = changed }

    func makeNSView(context: Context) -> Hook { Hook(changed) }
    func updateNSView(_ view: Hook, context: Context) { if DemoMode.isOn { view.look() } }

    final class Hook: NSView {
        let changed: (Bool) -> Void
        private var last: Bool?

        init(_ changed: @escaping (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            look()
        }

        @objc func look() {
            // Gone from the window it says nothing: the page's `onDisappear` ends the reading. It can come back.
            guard let window else { return last = nil }
            let isSeen = CallPageDemo.now?.isSeen ?? window.occlusionState.contains(.visible)
            guard isSeen != last else { return }
            last = isSeen
            // Not while SwiftUI builds the view.
            DispatchQueue.main.async { [self] in changed(isSeen) }
        }

        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Answers and the last meeting

/// A title that opens what is under it.
private struct CallSection<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: () -> Content
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Divider()
            Button { isOpen.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(title).font(KleothFont.section)
                    if let detail { Text(detail).font(KleothFont.small).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "expanded" : "collapsed")
            if isOpen { content().frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

/// What Check that has answered in this call, or how to ask.
private struct CallChecks: View {
    @ObservedObject private var check = LiveCheckController.sharedInstance()
    let folder: URL
    let isSaving: Bool
    @State private var answers: [CheckedAnswer] = []

    var body: some View {
        let readiness = CallPageDemo.now?.readiness ?? check.readiness
        Group {
            if readiness != .off, !answers.isEmpty {
                CallSection(title: MeetingText.checkedDuringCall, detail: MeetingText.answers(answers.count)) {
                    VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                        ForEach(answers) { answer in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(ClockTime.text(answer.seconds))
                                    .font(KleothFont.small)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                                    if let say = answer.say { Text(say).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true) }
                                    if !answer.detail.isEmpty { Text(answer.detail).fixedSize(horizontal: false, vertical: true) }
                                }
                                .textSelection(.enabled)
                            }
                        }
                    }
                }
            } else if readiness.isReady, !isSaving, !check.shortcutCollides, let keys = KeyboardShortcuts.getShortcut(for: .liveCheck)?.description {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                    Divider()
                    Text(MeetingText.pressToCheck(keys)).foregroundStyle(.secondary)
                }
            } else {
                // Something, so the answers are read.
                Color.clear.frame(height: 0)
            }
        }
        // A press has ended, or one begins.
        .task(id: check.machine.phase.isInFlight) {
            let folder = folder
            let read = await Task.detached(priority: .utility) { CheckedAnswer.all(in: LiveCheckRecordStore(meetingDir: folder).load()) }.value
            if !Task.isCancelled, read != answers { answers = read }
        }
    }
}

private struct CallLastTime: View {
    let lastTime: LastTime

    var body: some View {
        CallSection(title: MeetingText.lastTime(lastTime.date)) {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                if !lastTime.summary.isEmpty { Text(lastTime.summary).fixedSize(horizontal: false, vertical: true) }
                if lastTime.openTasks.isEmpty {
                    Text(MeetingText.noOpenTasks).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                        Text("Open tasks").fontWeight(.semibold)
                        ForEach(Array(lastTime.openTasks.enumerated()), id: \.offset) { _, task in
                            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                                Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                                Text(task).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .textSelection(.enabled)
        }
    }
}
