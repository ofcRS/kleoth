import AppKit
import KleothCore
import SwiftUI

/// The screen recordings by day, and the chosen one with its transcript. `ScreenRecordingController` is the only writer of
/// a recording's sidecar: what the viewer changes goes back through it.
struct ScreenRecordingsPage: View {
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        let shown = shown
        WindowColumnsView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                    WindowSearchField(prompt: "Search screen recordings", text: $main.recordingSearch)
                    WindowNotices()
                }
                .padding(.horizontal, KleothMetrics.spacingM)
                .padding(.vertical, KleothMetrics.spacingS)
                if !shown.isEmpty {
                    list(shown)
                } else if screenRecording.recordings.isEmpty {
                    WindowEmpty(WindowText.noScreenRecordings)
                } else {
                    WindowEmpty(WindowText.noScreenRecordingFound(main.recordingSearch))
                }
            }
        } page: {
            page
        }
        .toolbar { WindowHeader(title: WindowText.screenRecordings, count: shown.count) }
        .onChange(of: screenRecording.recordings, initial: true) { _, items in
            // Gone: the newest one. Before the first reading a link's choice stays.
            guard !items.isEmpty, !items.contains(where: { $0.id == main.selectedRecording }) else { return }
            main.selectedRecording = items.first?.id
        }
    }

    private func list(_ shown: [ScreenRecordingItem]) -> some View {
        ScrollViewReader { scroll in
            rows(shown)
                .onAppear { DispatchQueue.main.async { if let id = main.selectedRecording { scroll.scrollTo(id) } } }
                .onReceive(main.keysWanted) { if let id = main.selectedRecording { scroll.scrollTo(id) } }
        }
    }

    private func rows(_ shown: [ScreenRecordingItem]) -> some View {
        List(selection: $main.selectedRecording) {
            ForEach(groups(shown), id: \.label) { group in
                Section(group.label) {
                    ForEach(group.items) { item in
                        ScreenRecordingRow(item: item, isTranscribing: screenRecording.isTranscribing(item))
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") { screenRecording.reveal(item) }
                                Divider()
                                Button(role: .destructive) { screenRecording.trash(item) } label: {
                                    Label("Move to Trash", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(ListMarker())
    }

    @ViewBuilder private var page: some View {
        if let item = screenRecording.recordings.first(where: { $0.id == main.selectedRecording }) {
            RecordingDetailView(
                item: item,
                onSaveRecord: { screenRecording.saveRecord($0, for: item) },
                onTranscribe: { screenRecording.transcribe(item, tier: $0) },
                isTranscribing: screenRecording.isTranscribing(item),
                onReveal: { screenRecording.reveal(item) },
                onTrash: { screenRecording.trash(item) }
            )
            .id(item.id)
        } else {
            NoPage()
        }
    }

    /// Newest first already.
    private var shown: [ScreenRecordingItem] { ScreenRecordingListing.matching(screenRecording.recordings, main.recordingSearch) }

    private func groups(_ shown: [ScreenRecordingItem]) -> [(label: String, items: [ScreenRecordingItem])] {
        var result: [(label: String, items: [ScreenRecordingItem])] = []
        for item in shown {
            let label = RecordingFormat.dayLabel(item.recordedAt)
            if result.last?.label == label { result[result.count - 1].items.append(item) } else { result.append((label, [item])) }
        }
        return result
    }
}

/// Its name, then time, length and size, then the state of its transcript.
private struct ScreenRecordingRow: View {
    let item: ScreenRecordingItem
    let isTranscribing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.displayTitle)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(RecordingFormat.metadata(item))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            badge
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var badge: some View {
        if isTranscribing {
            HStack(spacing: KleothMetrics.spacingXS) {
                ProgressView()
                    .controlSize(.mini)
                KleothPill("Transcribing…", tint: KleothPalette.pendingTint)
            }
            .padding(.top, 1)
        } else {
            switch item.transcriptState {
            case .untranscribed:
                KleothPill("Not transcribed", systemImage: "text.badge.plus", tint: KleothPalette.pendingTint)
                    .padding(.top, 1)
            case .failed(let message):
                KleothPill("Failed", systemImage: "exclamationmark.triangle", tint: KleothPalette.failureTint)
                    .help(message)
                    .padding(.top, 1)
            case .transcribed:
                EmptyView()
            }
        }
    }
}

// MARK: - Formatting

/// Date / duration / size formatting for the recordings surfaces, kept next to
/// them (`MeetingFormat` is the equivalent).
enum RecordingFormat {
    /// Days as in the list of meetings.
    static func dayLabel(_ date: Date) -> String {
        MeetingList.dayTitle(date)
    }

    /// "3:14 PM · 02:14 · 48 MB". The duration is dropped until it is known —
    /// probing an `.mp4` per row would be file I/O inside a `List`, and a fresh
    /// recording's sidecar carries the measured value anyway.
    ///
    /// Reuses `ElapsedFormatter` so the row, the pill and the popover can never
    /// disagree about what "02:14" means.
    static func metadata(_ item: ScreenRecordingItem) -> String {
        var parts: [String] = []
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        parts.append(time.string(from: item.recordedAt))
        if let seconds = item.record?.durationSecs, seconds > 0 {
            parts.append(ElapsedFormatter.string(seconds: Int(seconds.rounded())))
        }
        parts.append(ScreenRecordingFileNaming.sizeText(bytes: item.sizeBytes))
        return parts.joined(separator: " · ")
    }
}
