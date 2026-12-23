import KleothCore
import SwiftUI

/// What a row says about a meeting: its state, or the first note of a ready
/// one. One line, 11 pt; nothing for a ready meeting with nothing to say.
struct MeetingStateLabel: View {
    private let condition: MeetingCondition

    /// See `KleothPill`: white over the focused selection's accent fill.
    @Environment(\.backgroundProminence) private var backgroundProminence
    @Environment(\.colorScheme) private var colorScheme

    init(_ condition: MeetingCondition) { self.condition = condition }

    var body: some View {
        if let text = condition.rowText {
            HStack(spacing: KleothMetrics.spacingXS) {
                symbol
                Text(text)
                    .foregroundStyle(prominent ? AnyShapeStyle(.white) : words)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.subheadline)
            .help(tooltip ?? text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(condition.spoken ?? text)
        }
    }

    private var prominent: Bool { backgroundProminence == .increased }

    /// The whole text; a note's second line too.
    private var tooltip: String? {
        guard condition.state.words == nil, let note = condition.notes.first else { return condition.state.words }
        return note.detail.map { "\(note.title): \($0)" } ?? note.title
    }

    private var words: AnyShapeStyle {
        switch condition.state {
        case .failed: AnyShapeStyle(KleothPalette.failureText)
        case .ready: AnyShapeStyle(KleothPalette.pendingText)
        default: AnyShapeStyle(.secondary)
        }
    }

    @ViewBuilder
    private var symbol: some View {
        switch condition.state {
        case .saving, .transcribing, .summarizing:
            ProgressView().controlSize(.mini)
                // White on the accent fill: the spinner takes no color of its own.
                .colorScheme(prominent ? .dark : colorScheme)
                .brightness(prominent ? 1 : 0)
        case .recording: image("record.circle", KleothPalette.recordingTint)
        case .waiting: image("clock", .secondary)
        case .failed: image("exclamationmark.triangle.fill", KleothPalette.failureTint)
        case .notTranscribed: image("waveform", .secondary)
        case .noSummary: image("doc.text", .secondary)
        case .ready: image("exclamationmark.triangle.fill", KleothPalette.pendingTint)
        }
    }

    private func image(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .imageScale(.small)
            .foregroundStyle(prominent ? .white : tint)
    }
}
