import AppKit
import KleothCore
import SwiftUI

/// The floating window "Check that" answers in (live-check design §3.7).
///
/// Like the pill's panel (`DictationPanel`) it never takes focus — the call
/// app keeps the keyboard — and it shows over full-screen Spaces. What is its
/// own:
///
/// - `sharingType = .none`: screen sharing leaves it out. Probed 2026-12-03
///   on macOS 26.6: a ScreenCaptureKit capture of the whole display (what
///   Zoom, Meet in Chrome and Teams share) shows what is under the window, a
///   `.readOnly` control window next to it is captured. Kleoth's own screen
///   recorder excludes the whole app anyway (`ScreenRecorder.makeFilter`).
/// - Not the pill: a separate window, never touching `KleothPillUI`.
/// - Movable by its background, so it can be pushed off whatever it covers.
final class LiveCheckPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: LiveCheckCardController.width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // `isFloatingPanel` sets `.floating`; `.statusBar` is written after it
        // (the `DictationPanel` order).
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        sharingType = .none
        isMovableByWindowBackground = true
        animationBehavior = .none
        isRestorable = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Puts the card on screen and keeps its frame in step with what it shows.
/// The SwiftUI view never sizes the window: it sits in a plain container
/// (an `NSHostingView` as a floating panel's `contentView` fights a
/// controller-set frame), and the height comes from `sizeThatFits`.
@MainActor
final class LiveCheckCardController {
    static let width: CGFloat = 380
    static let margin: CGFloat = 16
    static let maximumHeight: CGFloat = 460

    private weak var controller: LiveCheckController?
    private var panel: LiveCheckPanel?
    private var measurer: NSHostingController<LiveCheckCardView>?

    init(controller: LiveCheckController) {
        self.controller = controller
    }

    /// Shows the card, or brings it forward when it is already up (a press
    /// while a request runs).
    func show() {
        guard let panel = ensurePanel() else { return }
        if panel.isVisible {
            resize(panel)
        } else {
            place(panel)
        }
        panel.orderFrontRegardless()
    }

    /// After the phase changed: the new content's height, top edge kept.
    func refresh() {
        guard let panel, panel.isVisible else { return }
        // A turn later: the observed phase has reached the view by then.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.resize(panel)
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> LiveCheckPanel? {
        if let panel { return panel }
        guard let controller else { return nil }
        let panel = LiveCheckPanel()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 120))
        let hosting = NSHostingView(rootView: LiveCheckCardView(controller: controller))
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        measurer = NSHostingController(rootView: LiveCheckCardView(controller: controller))
        self.panel = panel
        return panel
    }

    private func height() -> CGFloat {
        let fitted = measurer?.sizeThatFits(in: NSSize(width: Self.width, height: Self.maximumHeight)).height ?? 120
        return min(max(fitted.rounded(.up), 64), Self.maximumHeight)
    }

    /// Top-right of the screen the pointer is on, under the menu bar.
    private func place(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let height = height()
        setFrame(panel, NSRect(
            x: visible.maxX - Self.width - Self.margin,
            y: visible.maxY - height - Self.margin,
            width: Self.width, height: height
        ))
    }

    private func resize(_ panel: NSPanel) {
        let height = height()
        let frame = panel.frame
        guard abs(frame.height - height) > 0.5 else { return }
        setFrame(panel, NSRect(x: frame.minX, y: frame.maxY - height, width: Self.width, height: height))
    }

    private func setFrame(_ panel: NSPanel, _ frame: NSRect) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            panel.setFrame(frame, display: true)
        }
    }
}

/// The card: what the press is doing, then the answer — the `Say:` line
/// large, the detail small — or why there is none, with Retry.
struct LiveCheckCardView: View {
    @ObservedObject var controller: LiveCheckController

    private static let corner: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            header
            content
        }
        .padding(KleothMetrics.spacingM + 2)
        .frame(width: LiveCheckCardController.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(surface)
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Check that")
    }

    @ViewBuilder
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }

    private var header: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Text("Check that")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if canCopy {
                Button { controller.copy() } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel("Copy")
            }
            Button { controller.close() } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help(closeHelp)
            .accessibilityLabel("Close")
            .accessibilityHint(closeHelp == "Close" ? "" : closeHelp)
        }
    }

    /// Closing kills Kleoth's ssh, never the agent's run on the VM (design
    /// §3.4): once the message is out, the card says the run goes on.
    private var closeHelp: String {
        switch controller.machine.phase {
        case .transcribing: "Close. Nothing has been sent to the agent yet."
        case .asking: "Close. The agent's run continues in T3 Code, and its answer stays in the meeting's thread."
        default: "Close"
        }
    }

    private var canCopy: Bool {
        switch controller.machine.phase {
        case .answered, .failed: true
        default: false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch controller.machine.phase {
        case .hidden:
            EmptyView()
        case let .notice(message):
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        case let .transcribing(since):
            if controller.isWaitingForPreparation {
                // §11: the meeting's thread is still reading up; this press's
                // message goes in right after.
                VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                    progress("The agent is finishing its preparation…", since: since)
                    Text("It read up on this meeting when the recording started. Your question goes in next.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                progress("Transcribing the latest minutes…", since: since)
            }
        case let .asking(since):
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                progress("Asking the agent…", since: since)
                if controller.isSlowAsk {
                    Text("Still looking: reading threads and running queries can take a minute.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case let .answered(answer):
            answerView(answer)
        case let .failed(reason, canRetry):
            VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                Label {
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(KleothPalette.failureTint)
                }
                .font(.callout)
                if canRetry {
                    Button("Retry") { controller.retry() }
                        .controlSize(.small)
                }
            }
        }
    }

    private func progress(_ title: String, since: Date) -> some View {
        HStack(spacing: KleothMetrics.spacingS) {
            ProgressView().controlSize(.small)
            Text(title).font(.callout)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text("\(max(0, Int(context.date.timeIntervalSince(since)))) s")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func answerView(_ answer: LiveCheckAnswer) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            if let say = answer.say {
                Text(say)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !answer.detail.isEmpty {
                // A reply without a Say: line is shown whole, at the reading size.
                Text(answer.detail)
                    .font(answer.say == nil ? .body : .callout)
                    .foregroundStyle(answer.say == nil ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(answer.say == nil ? 16 : 8)
            }
        }
    }
}
