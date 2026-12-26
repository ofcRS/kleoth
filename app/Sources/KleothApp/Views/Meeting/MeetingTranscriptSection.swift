import KleothCore
import SwiftUI

/// How much of the transcript is drawn. Belongs to the page, so a new transcript keeps it, but the page doesn't watch it:
/// hold it with `@State`.
@MainActor final class TranscriptDrawing: ObservableObject {
    struct Now: Equatable {
        /// The blocks, from the top, or from a turn the page goes to.
        var drawn: Set<Int> = []
        /// Room as high as the text of those that aren't drawn yet: only once the page goes to a turn further down.
        var places: [Int: CGFloat] = [:]
        /// That turn. It stays where it is on the screen while the others are drawn.
        var held: Int?
    }

    @Published private(set) var now = Now()
    var blocks: Int { now.drawn.count }
    var isWhole: Bool { blocks >= count }
    /// Asked with the turns there are now: `count` is from the last time the page was drawn.
    func isWhole(_ turns: Int) -> Bool { blocks >= TranscriptBlocks(turns: turns).count }
    /// Of a turn's words. Set as the page is drawn.
    var textWidth: CGFloat = 0 { didSet { if textWidth != oldValue, wanted != nil, !isWhole { measure() } } }

    private var count = 0
    private var isFilling = false
    private var turns: [Utterance] = []
    private var wanted: Int?
    /// The page is still on its way to that turn. Until then only it and what is around it is drawn: each further block would put the
    /// moment off when the page is laid out.
    var isOnItsWay: () -> Bool = { false }
    /// All is drawn and laid out.
    var onWhole: () -> Void = {}
    private var waitsUntil = ContinuousClock.now
    /// Counts the measurings; an overtaken one is dropped.
    private var measuring = 0
    /// Only for the `find` script: the places made wrong on purpose.
    static var demoError: CGFloat = 0

    /// One block at a time, so clicks and scrolling get through between them. The short wait matters: with blocks queued
    /// back to back the main loop never gets to lay out, and does all of them in one pass of seconds.
    fileprivate func fill(to count: Int) {
        self.count = count
        if now.drawn.contains(where: { $0 >= count }) { now.drawn = now.drawn.filter { $0 < count } }
        start()
    }

    /// The page goes to `turn`: its block comes next, and the others get places, so that drawing them moves nothing.
    func want(_ turn: Int, of turns: [Utterance]) {
        self.turns = turns
        count = TranscriptBlocks(turns: turns.count).count
        guard !isWhole else {
            if now.held != turn { now.held = turn }
            return
        }
        wanted = turn
        waitsUntil = .now + .seconds(2)
        if now.places.isEmpty { measure() } else { now.held = turn }
    }

    /// Another transcript: its blocks have other heights.
    func forgetPlaces() {
        measuring += 1
        wanted = nil
        if !now.places.isEmpty || now.held != nil { now = Now(drawn: now.drawn) }
    }

    /// About 55 ms for an hour.
    private func measure() {
        guard textWidth > 0 else { return }
        measuring += 1
        let number = measuring, width = textWidth, turns = turns, error = Self.demoError
        Task {
            let heights = await Task.detached(priority: .userInitiated) {
                let blocks = TranscriptBlocks(turns: turns.count)
                return (0..<blocks.count).map { TranscriptBlock.height(of: turns[blocks.turns(in: $0)], width: width) + error }
            }.value
            guard number == measuring, let wanted else { return }
            var new = now
            new.places = Dictionary(uniqueKeysWithValues: heights.enumerated().filter { !new.drawn.contains($0.offset) }.map { ($0.offset, $0.element) })
            new.held = wanted
            now = new
            start()
        }
    }

    private var next: Int? {
        let blocks = TranscriptBlocks(turns: count * TranscriptBlocks.size)
        return blocks.order(first: now.places.isEmpty ? 0 : wanted ?? 0, drawn: now.drawn).first
    }

    /// The turn wanted is drawn, or its place isn't known yet.
    private func isEnough(before next: Int) -> Bool {
        guard let wanted, !now.places.isEmpty else { return true }
        return now.held == wanted && abs(next - wanted / TranscriptBlocks.size) > 1
    }

    private func start() {
        guard !isFilling, !isWhole else { return }
        isFilling = true
        step()
    }

    private func step() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let next = self.next else {
                    self.isFilling = false
                    return self.onWhole()
                }
                if self.isOnItsWay(), self.isEnough(before: next), ContinuousClock.now < self.waitsUntil { return self.step() }
                var new = self.now
                new.drawn.insert(next)
                new.places[next] = nil
                self.now = new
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
    private let marks: PageMarks
    private let scroll: MeetingPageScroll
    private let tier: String?
    private let look: TranscriptBlock.Look
    private let play: (Int) -> Void
    private let rename: (String) -> Void

    /// `transcript` nil: not loaded yet, only the title. `tier`: `meta.json`'s.
    init(transcript: Transcript?, drawing: TranscriptDrawing, playing: PlayingTurn, marks: PageMarks, scroll: MeetingPageScroll, tier: String?, canPlay: Bool, canRename: Bool,
         isNarrow: Bool, play: @escaping (Int) -> Void, rename: @escaping (String) -> Void) {
        self.transcript = transcript
        self.drawing = drawing
        self.playing = playing
        self.marks = marks
        self.scroll = scroll
        self.tier = tier
        look = .init(canPlay: canPlay, canRename: canRename, isNarrow: isNarrow)
        self.play = play
        self.rename = rename
    }

    /// On the turn's first line, for scrolling.
    static func turnID(_ index: Int) -> String { "turn-\(index)" }

    /// Of a turn's words, in a page's column of `width`.
    static func textWidth(_ width: CGFloat) -> CGFloat { width - TranscriptBlock.beside }
    /// From a turn's first line down to the one that `offset` is in.
    static func above(_ offset: Int, in text: String, width: CGFloat) -> CGFloat {
        TranscriptBlock.nameHeight + TextHeight.above(offset, in: text, width: width)
    }

    var body: some View {
        MeetingSection("Transcript", detail: tier.map { TranscriptTier.isSOTA($0) ? "Cloud" : "On-device" }) {
            if let transcript { CopyLink("Copy Transcript") { MeetingCopyText.transcript(transcript) } }
        } content: {
            if let transcript {
                TranscriptBody(
                    turns: transcript.utterances, drawing: drawing, playing: playing, marks: marks, scroll: scroll, look: look, play: play, rename: rename)
            }
        }
    }
}

/// Alone in watching how much is drawn.
private struct TranscriptBody: View {
    let turns: [Utterance]
    @ObservedObject var drawing: TranscriptDrawing
    let playing: PlayingTurn
    let marks: PageMarks
    let scroll: MeetingPageScroll
    let look: TranscriptBlock.Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    var body: some View {
        let blocks = TranscriptBlocks(turns: turns.count)
        VStack(alignment: .leading, spacing: TranscriptBlock.spacing) {
            ForEach(0..<blocks.count, id: \.self) { block in
                if drawing.now.drawn.contains(block) {
                    PlayingBlock(
                        block: block, turns: turns[blocks.turns(in: block)], held: drawing.now.held, playing: playing, marks: marks, scroll: scroll,
                        look: look, play: play, rename: rename)
                } else if let height = drawing.now.places[block] {
                    Color.clear.frame(height: height).accessibilityHidden(true)
                }
            }
        }
        .onAppear { drawing.fill(to: blocks.count) }
        .onChange(of: blocks.count) { _, count in drawing.fill(to: count) }
    }
}

/// Watches the playing turn and the marks, and hands on only what is in its block.
private struct PlayingBlock: View {
    let block: Int
    let turns: ArraySlice<Utterance>
    let held: Int?
    @ObservedObject var playing: PlayingTurn
    @ObservedObject var marks: PageMarks
    let scroll: MeetingPageScroll
    let look: TranscriptBlock.Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    var body: some View {
        TranscriptBlock(
            turns: turns, playing: own(playing.index), held: own(held), marks: marks.blocks[block] ?? [:], scroll: scroll, look: look, play: play,
            rename: rename
        )
        .equatable()
    }

    private func own(_ turn: Int?) -> Int? { turn.flatMap { turns.indices.contains($0) ? $0 : nil } }
}

struct TranscriptBlock: View, Equatable {
    struct Look: Equatable { var canPlay: Bool, canRename: Bool, isNarrow: Bool }
    static let spacing: CGFloat = 4
    /// Counted for a demo's check: a block without a change isn't drawn again.
    @MainActor static var timesDrawn = 0

    let turns: ArraySlice<Utterance>
    let playing: Int?
    let held: Int?
    let marks: [Int: [PageFind.Mark]]
    let scroll: MeetingPageScroll
    let look: Look
    let play: (Int) -> Void
    let rename: (String) -> Void

    /// The closures do the same whatever page made them.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.playing == b.playing && a.held == b.held && a.look == b.look && a.marks == b.marks && a.turns == b.turns
    }

    /// Beside the words: the time, and room at the right.
    static let beside: CGFloat = 52 + 10 + KleothMetrics.spacingS
    /// From a turn's name to its words.
    static let nameHeight: CGFloat = 16 + 2

    /// As high as `turn(_:)` draws them, line by line.
    nonisolated static func height(of turns: ArraySlice<Utterance>, width: CGFloat) -> CGFloat {
        turns.reduce(-4) { sum, turn in
            sum + 4 + 16 + 2 + max(16, (TextHeight.of(turn.text, width: width) / 16).rounded() * 16) + 4 + 4
        }
    }

    var body: some View {
        let _ = Self.timesDrawn += 1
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
                (marks[index].map { Text(AttributedString.marked(turn.text, $0)) } ?? Text(turn.text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.trailing, KleothMetrics.spacingS)
        .background { if playing == index { RoundedRectangle(cornerRadius: 8).fill(.quaternary) } }
        .background { if held == index { MeetingPageMarker(part: .held, scroll: scroll, id: MeetingTranscriptSection.turnID(index)) } }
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
