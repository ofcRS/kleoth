import KleothCore
import SwiftUI

/// The summary (TL;DR), the first text of the page.
struct MeetingSummaryText: View {
    private let text: String

    init(_ text: String) { self.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if !text.isEmpty {
            Text(text)
                .font(KleothFont.lead)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The first paragraph, and the others after Show All. `MeetingPageFacts.overview` cuts them.
struct MeetingOverviewSection: View {
    private let first: String
    private let rest: String?
    @State private var isWhole = false

    init(first: String, rest: String?) {
        self.first = first
        self.rest = rest
    }

    var body: some View {
        MeetingSection("Overview") {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                Text(isWhole ? [first, rest].compactMap { $0 }.joined(separator: "\n\n") : first)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if rest != nil {
                    Button(isWhole ? "Show Less" : "Show All") { isWhole.toggle() }
                        .buttonStyle(.link)
                        .font(KleothFont.small)
                }
            }
        }
    }
}

/// A name and beside it what that person said; under it when narrow.
struct MeetingSaidSection: View {
    private let people: [SpeakerHighlight]
    private let transcript: Transcript?
    private let isNarrow: Bool

    init(highlights: [SpeakerHighlight], transcript: Transcript?, isNarrow: Bool) {
        people = MeetingPageFacts.said(highlights)
        self.transcript = transcript
        self.isNarrow = isNarrow
    }

    var body: some View {
        if !people.isEmpty {
            MeetingSection("What each person said") {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        let layout = isNarrow
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: KleothMetrics.spacingXS))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingM))
                        layout {
                            name(person.speaker)
                            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                                ForEach(Array(person.highlights.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The summary has the name; the colour goes by the speaker's id, and is grey until the transcript is there.
    private func name(_ speaker: String) -> some View {
        let id = SpeakerDisplay.id(named: speaker, in: transcript) ?? speaker
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            SpeakerDot(color: transcript == nil ? .secondary : KleothPalette.speakerColor(forSpeakerId: id, name: speaker))
            Text(SpeakerDisplay.name(id: id, name: speaker))
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: isNarrow ? nil : 110, alignment: .leading)
    }
}

/// What Check that answered during the call.
struct MeetingChecksSection: View {
    private let checks: [CheckedAnswer]
    private let canPlay: Bool
    private let play: (Double) -> Void

    init(_ checks: [CheckedAnswer], canPlay: Bool, play: @escaping (Double) -> Void) {
        self.checks = checks
        self.canPlay = canPlay
        self.play = play
    }

    var body: some View {
        if !checks.isEmpty {
            MeetingSection("Checked during the call") {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                    ForEach(checks) { check in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            MeetingTime(seconds: check.seconds, canPlay: canPlay) { play(check.seconds) }
                            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                                if let say = check.say {
                                    Text(say).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                                }
                                if !check.detail.isEmpty {
                                    Text(check.detail).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
