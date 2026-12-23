import KleothCore
import SwiftUI

/// What a row says about a meeting: its state, or the first note of a ready
/// one. One line, 11 pt; nothing for a ready meeting with nothing to say.
struct MeetingStateLabel: View {
    private let condition: MeetingCondition

    /// See `KleothPill`: white over the focused selection's accent fill.
    @Environment(\.backgroundProminence) private var backgroundProminence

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
        let words = condition.state.words
        guard words == nil || condition.state == .notSent, let note = condition.notes.first else { return words }
        return note.detail.map { "\(note.title): \($0)" } ?? note.title
    }

    private var words: AnyShapeStyle {
        switch condition.state {
        case .failed: AnyShapeStyle(KleothPalette.failureText)
        case .ready, .notSent: AnyShapeStyle(KleothPalette.pendingText)
        default: AnyShapeStyle(.secondary)
        }
    }

    @ViewBuilder
    private var symbol: some View {
        switch condition.state {
        case .saving, .transcribing, .summarizing:
            if prominent {
                WhiteSpinner()
            } else {
                ProgressView().controlSize(.mini)
            }
        case .recording: image("record.circle", KleothPalette.recordingTint)
        case .waiting: image("clock", .secondary)
        case .failed: image("exclamationmark.triangle.fill", KleothPalette.failureTint)
        case .notTranscribed: image("waveform", .secondary)
        case .noSummary: image("doc.text", .secondary)
        case .ready, .notSent: image("exclamationmark.triangle.fill", KleothPalette.pendingTint)
        }
    }

    private func image(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .imageScale(.small)
            .foregroundStyle(prominent ? .white : tint)
    }
}

/// The mini spinner in white, for the accent fill: the system's own takes no
/// color, and is hardly seen there.
private struct WhiteSpinner: View {
    private static let spokes = 8

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let head = Int(timeline.date.timeIntervalSinceReferenceDate * 10) % Self.spokes
            ZStack {
                ForEach(0..<Self.spokes, id: \.self) { spoke in
                    let age = (head - spoke + Self.spokes) % Self.spokes
                    Capsule()
                        .fill(.white.opacity(max(0.35, 1 - Double(age) * 0.13)))
                        .frame(width: 1.5, height: 3.25)
                        .offset(y: -3.25)
                        .rotationEffect(.degrees(Double(spoke) * 360 / Double(Self.spokes)))
                }
            }
            .frame(width: 10, height: 10)   // the system's size
        }
    }
}
