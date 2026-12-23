import KleothCore
import SwiftUI

/// Which turn is heard, watched by the transcript's blocks alone: a page that watched it would lay itself out again at
/// every turn (300 instead of 60 ms for an hour).
@MainActor final class PlayingTurn: ObservableObject {
    @Published private(set) var index: Int?
    /// Nil: none.
    func set(_ index: Int?) { if index != self.index { self.index = index } }
}

/// How much of the transcript is drawn. Belongs to the page, so a new transcript keeps it, but the page doesn't watch it:
/// hold it with `@State`.
@MainActor final class TranscriptDrawing: ObservableObject {
    @Published private(set) var blocks = 0
    private var wanted = 0
    private var isFilling = false

    /// Everything up to `turn` at once, to scroll there.
    func draw(upTo turn: Int) {
        let needed = TranscriptBlocks.needed(for: turn)
        if needed > blocks { blocks = needed }
    }

    /// One block at a time, so clicks and scrolling get through between them. The short wait matters: with blocks queued
    /// back to back the main loop never gets to lay out, and does all of them in one pass of seconds.
    fileprivate func fill(to count: Int) {
        wanted = count
        guard !isFilling, blocks < wanted else { return }
        isFilling = true
        step()
    }

    private func step() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.blocks < self.wanted else { return self.isFilling = false }
                self.blocks += 1
                self.step()
            }
        }
    }
}

/// Who, when, and the words. A plain `VStack`, never lazy: scrolling to a turn needs exact offsets.
struct MeetingTranscriptSection: View {
    private let transcript: Transcript?
    private let drawing: TranscriptDrawing
    private let playing: PlayingTurn
    private let tier: String?
    private let look: TranscriptBlock.Look
    private let play: (Int) -> Void
    private let rename: (String) -> Void

    /// `transcript` nil: not loaded yet, only the title. `tier`: `meta.json`'s.
    init(transcript: Transcript?, drawing: TranscriptDrawing, playing: PlayingTurn, tier: String?, canPlay: Bool, canRename: Bool,
         isNarrow: Bool, play: @escaping (Int) -> Void, rename: @escaping (String) -> Void) {
        self.transcript = transcript
        self.drawing = drawing
        self.playing = playing
        self.tier = tier
        look = .init(canPlay: canPlay, canRename: canRename, isNarrow: isNarrow)
        self.play = play
        self.rename = rename
    }

    /// On the turn's first line, for scrolling.
    static func turnID(_ index: Int) -> String { "turn-\(index)" }

    var body: some View {
        MeetingSection("Transcript", detail: tier.map { TranscriptTier.isSOTA($0) ? "Cloud" : "On-device" }) {
            if let transcript { CopyLink("Copy Transcript") { MeetingCopyText.transcript(transcript) } }
        } content: {
            if let transcript {
                TranscriptBody(turns: transcript.utterances, drawing: drawing, playing: playing, look: look, play: play, rename: rename)
            }
        }
    }
}

/// Alone in watching how much is drawn.
private struct TranscriptBody: View {
    let turns: [Utterance]
    @ObservedObject var drawing: TranscriptDrawing
    let playing: PlayingTurn
    let look: TranscriptBlock.Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    var body: some View {
        let blocks = TranscriptBlocks(turns: turns.count)
        VStack(alignment: .leading, spacing: TranscriptBlock.spacing) {
            ForEach(0..<min(drawing.blocks, blocks.count), id: \.self) { block in
                PlayingBlock(turns: turns[blocks.turns(in: block)], playing: playing, look: look, play: play, rename: rename)
            }
        }
        .onAppear { drawing.fill(to: blocks.count) }
        .onChange(of: blocks.count) { _, count in drawing.fill(to: count) }
    }
}

/// Watches the playing turn, and hands it on only to the block that has it.
private struct PlayingBlock: View {
    let turns: ArraySlice<Utterance>
    @ObservedObject var playing: PlayingTurn
    let look: TranscriptBlock.Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    var body: some View {
        TranscriptBlock(
            turns: turns, playing: playing.index.flatMap { turns.indices.contains($0) ? $0 : nil }, look: look, play: play, rename: rename
        )
        .equatable()
    }
}

private struct TranscriptBlock: View, Equatable {
    struct Look: Equatable { var canPlay: Bool, canRename: Bool, isNarrow: Bool }
    static let spacing: CGFloat = 4

    let turns: ArraySlice<Utterance>
    let playing: Int?
    let look: Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    /// The closures do the same whatever page made them.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.playing == b.playing && a.look == b.look && a.turns == b.turns
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(turns.indices, id: \.self) { index in turn(index) }
        }
    }

    private func turn(_ index: Int) -> some View {
        let turn = turns[index]
        let name = SpeakerDisplay.name(id: turn.speakerId, name: turn.speakerName)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            MeetingTime(seconds: turn.start, canPlay: look.canPlay) { play(index) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    SpeakerDot(color: KleothPalette.speakerColor(forSpeakerId: turn.speakerId, name: turn.speakerName))
                    Text(name)
                        .fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel([name, turn.start.map(ClockTime.text)].compactMap { $0 }.joined(separator: ", "))
                }
                .id(MeetingTranscriptSection.turnID(index))
                .contextMenu { Button("Rename Speaker…") { rename(turn.speakerId) }.disabled(!look.canRename) }
                Text(turn.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.trailing, KleothMetrics.spacingS)
        .background { if playing == index { RoundedRectangle(cornerRadius: 8).fill(.quaternary) } }
    }
}

/// A moment of the meeting: a link that plays from there, plain text without sound, an empty place without a time.
struct MeetingTime: View {
    let seconds: Double?
    let canPlay: Bool
    let play: () -> Void

    var body: some View {
        Group {
            if let seconds {
                if canPlay {
                    Button(action: play) { Text(ClockTime.text(seconds)) }
                        .buttonStyle(.link)
                        .accessibilityLabel(MeetingText.playFrom(seconds))
                        .help(MeetingText.playFrom(seconds))
                } else {
                    Text(ClockTime.text(seconds)).foregroundStyle(.secondary)
                }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .font(KleothFont.small.monospacedDigit())
        .frame(width: 52, alignment: .trailing)
    }
}
