import AppKit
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

/// A name and beside it what that person said; under it when narrow, or when a word of a name is too wide for the column.
struct MeetingSaidSection: View {
    private let people: [SpeakerHighlight]
    private let transcript: Transcript?
    private let isNarrow: Bool
    private static let nameWidth: CGFloat = 110
    private static let dotSpacing: CGFloat = 6

    init(highlights: [SpeakerHighlight], transcript: Transcript?, isNarrow: Bool) {
        people = MeetingPageFacts.said(highlights)
        self.transcript = transcript
        self.isNarrow = isNarrow
    }

    var body: some View {
        if !people.isEmpty {
            let isStacked = isNarrow || !people.allSatisfy { fits(shownName($0.speaker)) }
            MeetingSection("What each person said") {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        let layout = isStacked
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: KleothMetrics.spacingXS))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingM))
                        layout {
                            name(person.speaker, isStacked: isStacked)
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
    private func name(_ speaker: String, isStacked: Bool) -> some View {
        let id = id(speaker)
        return HStack(alignment: .firstTextBaseline, spacing: Self.dotSpacing) {
            SpeakerDot(color: transcript == nil ? .secondary : KleothPalette.speakerColor(forSpeakerId: id, name: speaker))
            Text(shownName(speaker))
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: isStacked ? nil : Self.nameWidth, alignment: .leading)
    }

    private func id(_ speaker: String) -> String { SpeakerDisplay.id(named: speaker, in: transcript) ?? speaker }
    private func shownName(_ speaker: String) -> String { SpeakerDisplay.name(id: id(speaker), name: speaker) }

    /// Every word on one line of the column; a hyphen doesn't end a word.
    private func fits(_ name: String) -> Bool {
        let font = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
        let room = Self.nameWidth - 8 - Self.dotSpacing
        return name.split(whereSeparator: \.isWhitespace).allSatisfy {
            (String($0) as NSString).size(withAttributes: [.font: font]).width.rounded(.up) <= room
        }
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
