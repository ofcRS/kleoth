import AppKit
import KleothCore
import SwiftUI

struct DictationRowContent: Equatable, Identifiable {
    var entry: DictationLogEntry
    /// On the day's first row.
    var dayTitle: String?, dayDate: String?
    var endsDay: Bool
    var time: String?
    var isOpen: Bool, isSelected: Bool
    /// Being transcribed.
    var isBusy: Bool
    var hasSound: Bool
    var note: DictationNote?
    var isNarrow: Bool

    var id: DictationLogEntry.ID { entry.id }
}

/// Day, time, text and app; open: the whole text, what was heard, and how it came about.
struct DictationRow: View, @MainActor Equatable {
    static let widest: CGFloat = 870

    /// Of the widest time there is, "10:58 PM" where the clock has twelve hours.
    private static let timeWidth: CGFloat = {
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        let evening = Calendar.current.date(bySettingHour: 22, minute: 58, second: 0, of: Date()) ?? Date()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        return (time.string(from: evening) as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 2
    }()

    let content: DictationRowContent
    let retry: (DictationLogEntry.ID, _ onDevice: Bool) -> Void
    @State private var showsReplaced = false

    static func == (one: Self, other: Self) -> Bool { one.content == other.content }

    private var entry: DictationLogEntry { content.entry }

    var body: some View {
        Group {
            if content.isNarrow {
                VStack(alignment: .leading, spacing: 2) {
                    if content.dayTitle != nil { day.padding(.horizontal, 10).padding(.top, KleothMetrics.spacingS) }
                    row
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) { day }
                        .padding(.top, 5)
                        .frame(width: 126, alignment: .leading)
                    row
                }
            }
        }
        .frame(maxWidth: Self.widest)
        .frame(maxWidth: .infinity)
        .padding(.bottom, content.endsDay ? KleothMetrics.spacingS : 0)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var day: some View {
        if let title = content.dayTitle {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .bold))
                if let date = content.dayDate { Text(date).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingM) {
            Text(content.time ?? "")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: Self.timeWidth, alignment: .leading)
            Group {
                if entry.isPending { pending } else if content.isOpen { open } else { closed }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if content.isOpen {
                // A click on the text selects it.
                Button { MainWindow.shared.toggle(entry.id) } label: { Image(systemName: "chevron.up").frame(width: 20, height: 16).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .accessibilityHidden(true)
                    .help("Close")
            } else if let app = entry.appName, !app.isEmpty {
                Text(app)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .trailing)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(content.isOpen ? 0.55 : content.isSelected ? 0.8 : 0))
        }
        .accessibilityElement(children: content.isOpen || entry.isPending ? .contain : .ignore)
        .accessibilityLabel(DictationListing.spoken(entry, time: content.time))
        .accessibilityValue(content.isOpen ? "Open" : "Closed")
        .accessibilityAction(named: content.isOpen ? "Close" : "Open") { MainWindow.shared.toggle(entry.id) }
    }

    private var closed: some View {
        Text(DictationListing.preview(entry))
            .lineLimit(2)
            .truncationMode(.tail)
    }

    private var open: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(DictationListing.text(entry))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let heard = DictationListing.heard(entry) { quoted("Heard: \(heard)") }
            if showsReplaced, let replaced = entry.replacedText { quoted("Replaced: \(replaced)") }
            KleothFlowLayout(spacing: KleothMetrics.spacingS) {
                CopyButton("Copy", DictationListing.text(entry))
                if let heard = DictationListing.heard(entry) { CopyButton("Copy What Was Heard", heard) }
                if let replaced = entry.replacedText, !replaced.isEmpty {
                    if showsReplaced { CopyButton("Copy Replaced Text", replaced) } else { Button("Show Replaced Text") { showsReplaced = true } }
                }
            }
            line
            if content.note == .copied { small("Copied to the clipboard.") }
        }
    }

    private func quoted(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var line: some View {
        let text = DictationListing.line(entry)
        if !text.isEmpty { small(text).help(DictationListing.help(entry) ?? "") }
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Not transcribed

    private var pending: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(KleothPalette.pendingTint)
                    .imageScale(.small)
                    .accessibilityHidden(true)
                Text("Not transcribed. \(DictationListing.failure(entry, hasSound: content.hasSound) ?? "")")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if content.isBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Transcribing…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if content.hasSound {
                KleothFlowLayout(spacing: KleothMetrics.spacingS) {
                    Button("Try Again in the Cloud") { retry(entry.id, false) }
                    Button("Try Again On-device") { retry(entry.id, true) }.help(WindowText.tryAgainOnDevice)
                }
                // A failure of the transcription is the row's reason already.
                if case .failed(let reason)? = content.note, reason != entry.transcriptionError {
                    Text(reason)
                        .font(.system(size: 12))
                        .foregroundStyle(KleothPalette.failureText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                small(WindowText.tryAgain)
            } else {
                Button("Delete…") { WindowQuestions.shared.dictations = [entry.id] }
            }
            if content.isOpen { pendingLine }
        }
    }

    /// Length and app: there is nothing else to say about it.
    @ViewBuilder private var pendingLine: some View {
        let parts = [entry.durationSeconds.map { ClockTime.spoken(max(1, $0.rounded())) }, entry.appName].compactMap { $0 }
        if !parts.isEmpty { small(parts.joined(separator: " · ")) }
    }
}

/// Says "Copied" for a moment.
private struct CopyButton: View {
    private let title: String, text: String
    @State private var copies = 0
    @State private var isCopied = false

    init(_ title: String, _ text: String) {
        self.title = title
        self.text = text
    }

    var body: some View {
        Button(isCopied ? "Copied" : title) {
            Clipboard.copy(text)
            isCopied = true
            copies += 1
        }
        .task(id: copies) {
            guard isCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
    }
}
