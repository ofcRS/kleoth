import AppKit
import KleothCore
import SwiftUI

/// The first thing in the toolbar: where you are, how much is there, and the filter. As wide as the list, so what comes
/// after it stands over the page.
struct WindowHeader: ToolbarContent {
    let title: String
    let count: Int?
    /// Nil: no filter here.
    var isOnlyForYou: Bool?
    var isOverList = true

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { content }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { content }
        }
    }

    private var content: some View {
        WindowHeaderContent(title: title, count: count, isOnlyForYou: isOnlyForYou, isOverList: isOverList)
    }
}

private struct WindowHeaderContent: View {
    @ObservedObject private var width = WindowLayout.shared.header
    let title: String
    let count: Int?
    let isOnlyForYou: Bool?
    let isOverList: Bool

    var body: some View {
        if isOverList {
            HStack(spacing: KleothMetrics.spacingS) {
                // No `Spacer` in here: AppKit would take the whole item for a space.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        name.fixedSize()
                        number.fixedSize()
                    }
                    name
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                filter
            }
            .frame(width: width.now)
            .background(HeaderStart())
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) { name; number }
                .fixedSize()
                .padding(.leading, KleothMetrics.spacingXS)
        }
    }

    private var name: some View {
        Text(title)
            .font(.system(size: 15, weight: .bold))
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var number: some View {
        if let count {
            Text(count, format: .number)
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var filter: some View {
        if let isOnlyForYou {
            Toggle(isOn: Binding(get: { isOnlyForYou }, set: { MainWindow.shared.setOnlyForYou($0) })) {
                Label(WindowText.onlyForYou, systemImage: "line.3.horizontal.decrease")
                    .labelStyle(.iconOnly)
            }
            .toggleStyle(.button)
            .help(WindowText.onlyForYouHelp)
        }
    }
}

/// Between list and page: a hairline that can be dragged.
struct ColumnDivider: View {
    @ObservedObject private var layout = WindowLayout.shared
    @State private var start: CGFloat?

    var body: some View {
        Divider()
            .ignoresSafeArea()
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let from = start ?? layout.list
                            start = from
                            layout.drag(list: from + drag.translation.width)
                        }
                        .onEnded { _ in
                            start = nil
                            layout.dragEnded()
                        })
            }
            .zIndex(1)
            .accessibilityHidden(true)
    }
}

/// Where the search field of a list would be: opens the find panel.
struct WindowSearchButton: View {
    var body: some View {
        Button { FindPanel.shared.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                Text(WindowText.searchEverything)
                Spacer(minLength: 0)
                Text("⌘K").font(.system(size: 12)).accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, KleothMetrics.spacingS)
            .frame(height: 28)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The list holds only what was found.
struct FoundLine: View {
    let words: String

    var body: some View {
        HStack(spacing: KleothMetrics.spacingXS) {
            Text(WindowText.found(words))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button { MainWindow.shared.clearFound() } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show all meetings")
            .accessibilityLabel("Show all meetings")
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, KleothMetrics.spacingXS)
    }
}

/// Over a list. The system's own belongs to a column of the split view, and the list isn't one.
struct WindowSearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, KleothMetrics.spacingS)
        .frame(height: 28)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }
}

/// What is said over the rows of every section: a running meeting, a start that failed, settings that can't be read.
struct WindowNotices: View {
    @EnvironmentObject private var controller: RecordingController
    @ObservedObject private var access = SettingsAccess.shared
    @ObservedObject private var live = LiveCalls.shared

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            if let since = controller.recordingSince {
                RecordingStrip(title: live.current?.title, since: since) {
                    if let call = live.current { MainWindow.shared.open(call: call) }
                } stop: {
                    Task { await controller.stop() }
                }
            }
            if let failure = controller.startFailure { StartFailureLine(failure) }
            if let message = controller.windowMessage {
                HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                    KleothStatusLabel(message, systemImage: "exclamationmark.triangle.fill", tone: .pending)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    MenuCloseButton { controller.windowMessage = nil }
                }
            }
            if case .unavailable = access.availability { SettingsUnavailableNotice(access: access) }
        }
    }
}

/// A meeting is being recorded: the list's row for the call. A click opens its page.
struct RecordingStrip: View {
    let title: String?
    let since: Date
    let open: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    if let title {
                        Text(title)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    HStack(spacing: KleothMetrics.spacingXS) {
                        Image(systemName: "record.circle").accessibilityHidden(true)
                        Text("Recording ·")
                        ElapsedClock(since: since)
                    }
                    .font(KleothFont.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(MeetingText.openCall)
            Button(action: stop) {
                Label("Stop", systemImage: "stop.fill")
                    .padding(.horizontal, KleothMetrics.spacingS)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.22), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MeetingText.stopRecording)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, KleothMetrics.spacingM)
        .padding(.vertical, KleothMetrics.spacingS)
        .background(Self.red, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    /// White is readable on it; not on the system's red.
    private static let red = Color(red: 0.78, green: 0.13, blue: 0.13)
}

/// Why a recording did not start, whole.
struct StartFailureLine: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        KleothStatusLabel(text, systemImage: "exclamationmark.triangle.fill", tone: .failure)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A list or a page with nothing in it: a sentence, and what helps.
struct WindowEmpty<Actions: View>: View {
    private let text: String
    private let actions: Actions

    init(_ text: String, @ViewBuilder actions: () -> Actions) {
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: KleothMetrics.spacingM) {
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 260)
            actions
        }
        .padding()
        // A height of its own: SwiftUI measures the text at zero width, one letter a line.
        .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
    }
}

extension WindowEmpty where Actions == EmptyView {
    init(_ text: String) { self.init(text) {} }
}

/// At the top right of a page.
struct WindowFilterField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        // The toolbar's own glass is around it on macOS 26.
        if #available(macOS 26, *) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                field.textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
        } else {
            field.textFieldStyle(.roundedBorder)
        }
    }

    private var field: some View {
        TextField(prompt, text: $text)
            .frame(width: 180)
            .onExitCommand { text = "" }
    }
}
