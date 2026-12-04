import Foundation

/// Background transcription while a meeting records (live-check design §11):
/// the tail goes to Scribe in closed chunks of about ``targetSeconds``, each
/// ending at a pause, so the session holds the whole meeting's text and a
/// press transcribes only the minutes since the last chunk. Pure: the
/// session hands it the clock and the two lanes' per-hop energy.
///
/// Why 150 s: Scribe's time grows with the audio (≈ 3–4 s for 60 s, 10–11 s
/// for 300 s on the probe, 23 s for 300 s in a real meeting) on top of a
/// fixed few seconds per call. A press now waits for the remainder since the
/// last chunk — 75 s on average, at most about 155 s — instead of the 300 s
/// window, while an hour of meeting is only ~24 calls. Scribe bills by the
/// second, so smaller chunks would not cost less (each adds a 1.5 s overlap)
/// but would give diarization and the language guess less to work with.
public enum LiveCheckChunking {
    /// A chunk's length, from its start to its cut.
    public static let targetSeconds = 150.0
    /// The cut goes to the longest pause in the last this-many seconds of a
    /// chunk (130–150 s on time).
    public static let searchSeconds = 20.0
    /// The longest span one chunk covers: one that is overdue (after Scribe
    /// failed) catches up at most this much at once. The ring holds it plus
    /// a margin (`LiveCheckSettings.tailSeconds`).
    public static let maximumSpanSeconds = 300.0
    /// A word that ends this close to the end of the audio may have been cut
    /// off: the chunk's text stops before it, and the next chunk hears it whole.
    public static let guardSeconds = 0.25
    /// The chunker looks at the clock at most this often.
    public static let tickSeconds = 5.0
    /// Audio this close to the ring's oldest sample is not trusted to still be
    /// there when the snapshot is read.
    public static let ringMarginSeconds = 5.0

    /// The oldest moment a ring of `ringSeconds` still holds safely at `now`
    /// (``ringMarginSeconds`` inside its oldest sample).
    public static func oldestHeld(now: Double, ringSeconds: Double) -> Double {
        max(0, now - ringSeconds + ringMarginSeconds)
    }

    /// The next chunk: words from `start` are new; the cut goes in
    /// `searchStart…searchEnd`.
    public struct Span: Sendable, Equatable {
        public var start: Double
        /// Where the text ended when the audio between there and `start` is no
        /// longer held (Scribe failed, or the background was held, for longer
        /// than the ring keeps): a gap the thread is told about. nil when the
        /// chunk follows on.
        public var gapFrom: Double?
        public var searchStart: Double
        public var searchEnd: Double
    }

    /// The chunk due at `now` (the lagging live lane, `LiveTail.now`), or nil
    /// when none is: less than ``targetSeconds`` since `through` (where the
    /// session's text ends). `oldestHeld` = the oldest moment the ring still
    /// holds safely. An overdue chunk covers everything up to `now`, at most
    /// ``maximumSpanSeconds``.
    public static func nextSpan(through: Double, now: Double, oldestHeld: Double) -> Span? {
        var start = max(0, through)
        var gapFrom: Double?
        if start < oldestHeld {
            gapFrom = start
            start = oldestHeld
        }
        guard now - start >= targetSeconds else { return nil }
        let searchEnd = min(now, start + maximumSpanSeconds)
        return Span(start: start, gapFrom: gapFrom, searchStart: searchEnd - searchSeconds, searchEnd: searchEnd)
    }

    /// Where a chunk ends, and how long the pause there is.
    public struct Cut: Sendable, Equatable {
        public var at: Double
        public var pauseSeconds: Double
    }

    /// The cut inside the span the envelopes cover (both lanes' per-hop RMS
    /// from `from`, `hopSeconds` apart): the middle of the longest run of
    /// hops in which BOTH lanes are quiet, the later of two equal runs. Quiet
    /// = under twice the span's quietest level (both lanes' louder one), so a
    /// room's steady tone counts as quiet, and never under the speech floor.
    /// With no pause at all (20 s of overlapping speech) that is the quietest
    /// moment, and the word guard (``committedEnd(words:audioEnd:keepFrom:)``)
    /// keeps a word split there out of the chunk.
    public static func cut(mic: [Float], system: [Float], hopSeconds: Double, from: Double, floor: Float = 0.003) -> Cut {
        let count = max(mic.count, system.count)
        guard count > 0 else { return Cut(at: from, pauseSeconds: 0) }
        let level = (0..<count).map { index in
            max(index < mic.count ? mic[index] : 0, index < system.count ? system[index] : 0)
        }
        let limit = max(floor, 2 * (level.min() ?? 0))
        var best = (start: 0, length: 0)
        var runStart = 0
        var runLength = 0
        for index in 0..<count {
            if level[index] < limit {
                if runLength == 0 { runStart = index }
                runLength += 1
                if runLength >= best.length { best = (runStart, runLength) }
            } else {
                runLength = 0
            }
        }
        let middle = Double(best.start) + Double(best.length) / 2
        return Cut(at: from + middle * hopSeconds, pauseSeconds: Double(best.length) * hopSeconds)
    }

    /// Where a transcription's text safely ends: the audio's end, unless a
    /// word ends within ``guardSeconds`` of it (or past it) — Scribe heard
    /// it cut off — or speech runs into the end that no word covers (Scribe
    /// may drop a word it heard only half of): `trailingSpeech`, where that
    /// last run of speech starts (``trailingSpeech(mic:system:hopSeconds:from:floor:)``).
    /// Then the text stops in the middle of the silence before that word or
    /// speech (a little before its start when the words before run into it:
    /// ``touchingBackoffSeconds``), and the next chunk hears it whole. Never
    /// on the word's own start: the next pass times the same word a few tens
    /// of milliseconds differently, and a boundary there would lose or repeat it.
    /// `words` on the meeting clock, in any order; only those from `keepFrom`
    /// count.
    public static func committedEnd(
        words: [(start: Double, end: Double)], audioEnd: Double, keepFrom: Double, trailingSpeech: Double? = nil
    ) -> Double {
        let kept = words.filter { $0.start >= keepFrom }.sorted { $0.start < $1.start }
        var end = audioEnd
        if let index = kept.firstIndex(where: { $0.end > audioEnd - guardSeconds }) {
            end = min(end, quietBefore(kept[index].start, words: kept[..<index]))
        }
        if let speech = trailingSpeech, speech < audioEnd {
            end = min(end, quietBefore(speech, words: kept.filter { $0.end <= speech }[...]))
        }
        return min(audioEnd, max(keepFrom, end))
    }

    /// How far before a word's start the text stops when nothing is silent
    /// before it (the words touch, or none comes before it): far enough that
    /// the next pass, timing the word a few tens of milliseconds earlier,
    /// still finds it after the boundary.
    public static let touchingBackoffSeconds = 0.12

    /// The middle of the silence before `moment` after the last of `words`;
    /// when they run into it, ``touchingBackoffSeconds`` before it, but no
    /// nearer the start of the word before than to `moment` (half its length).
    static func quietBefore(_ moment: Double, words: ArraySlice<(start: Double, end: Double)>) -> Double {
        if let before = words.map(\.end).max(), before < moment { return (before + moment) / 2 }
        guard let previous = words.filter({ $0.start < moment }).map(\.start).max() else {
            return moment - touchingBackoffSeconds
        }
        return moment - min(touchingBackoffSeconds, (moment - previous) / 2)
    }

    /// How far back ``trailingSpeech(mic:system:hopSeconds:from:floor:)`` looks.
    public static let trailingLookbackSeconds = 3.0

    /// Where the speech that runs into the end of a snapshot starts, from
    /// both lanes' per-hop RMS (from `from`): nil when the last hop is quiet
    /// (a cut in a pause). Quiet is judged as in ``cut(mic:system:hopSeconds:from:floor:)``
    /// over the last ``trailingLookbackSeconds``; speech through all of them
    /// starts at their beginning.
    public static func trailingSpeech(mic: [Float], system: [Float], hopSeconds: Double, from: Double, floor: Float = 0.003) -> Double? {
        let count = max(mic.count, system.count)
        guard count > 0 else { return nil }
        let first = max(0, count - Int((trailingLookbackSeconds / hopSeconds).rounded()))
        let level = (first..<count).map { index in
            max(index < mic.count ? mic[index] : 0, index < system.count ? system[index] : 0)
        }
        let limit = max(floor, 2 * (level.min() ?? 0))
        guard let last = level.last, last >= limit else { return nil }
        var start = level.count - 1
        while start > 0, level[start - 1] >= limit { start -= 1 }
        return from + Double(first + start) * hopSeconds
    }

    /// How long the chunker waits after `failures` failed chunks in a row
    /// before it tries again: 30, 60, 120, then 240 s. One chunk in flight at
    /// most, so a slow or failing Scribe never piles calls up; the span waits
    /// (a press transcribes it meanwhile), and what outgrows the ring becomes
    /// a gap the thread is told about.
    public static func retryDelay(afterFailures failures: Int) -> Double {
        guard failures > 0 else { return 0 }
        return min(240, 30 * pow(2, Double(min(failures, 4) - 1)))
    }
}

/// A span of the meeting nobody transcribed and the ring no longer holds,
/// meeting clock.
public struct LiveCheckGap: Sendable, Equatable {
    /// Why nobody transcribed it in time: the thread is told in these terms.
    public enum Cause: String, Sendable, Equatable {
        /// Scribe failed (the last background chunk before it had failed).
        case failed
        /// Background transcription was switched off mid-meeting, or held
        /// while no press could happen (design §11).
        case off
    }

    public var from: Double
    public var to: Double
    public var cause: Cause

    public init(from: Double, to: Double, cause: Cause = .failed) {
        self.from = from
        self.to = to
        self.cause = cause
    }

    public var seconds: Double { max(0, to - from) }
}

/// What the session has heard of the meeting so far (design §11): the words
/// of every chunk and press, in time order, through ``through``. Kept in
/// memory only, for the meeting's thread; never written to disk.
public struct LiveCheckHeard: Sendable, Equatable {
    public private(set) var words: [LiveCheckWord] = []
    /// The meeting clock up to which the text is complete.
    public private(set) var through: Double = 0
    public private(set) var gaps: [LiveCheckGap] = []

    public init() {}

    /// Adds a transcription of `from…end`: its words that start there (an
    /// overlap already held is never added twice). `from` past ``through`` =
    /// the audio between was lost: a gap, for `cause`. Nothing older than
    /// ``through`` changes, and a span that ends before it adds nothing.
    public mutating func append(_ new: [LiveCheckWord], from: Double, through end: Double, gapCause: LiveCheckGap.Cause = .failed) {
        guard end > through else { return }
        if from > through + 0.001 { gaps.append(LiveCheckGap(from: through, to: from, cause: gapCause)) }
        let start = max(from, through)
        let added = new.enumerated()
            .filter { $0.element.start >= start && $0.element.start < end }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
        words.append(contentsOf: added)
        through = end
    }

    /// The words from `from` on.
    public func words(from: Double) -> [LiveCheckWord] {
        guard let first = words.firstIndex(where: { $0.start >= from }) else { return [] }
        return Array(words[first...])
    }

    /// The words from `from` on, as lines.
    public func lines(from: Double) -> [LiveCheckLine] {
        LiveCheckTranscript.lines(words(from: from))
    }

    /// The gaps that reach past `from`, cut to start there.
    public func gaps(from: Double) -> [LiveCheckGap] {
        gaps.filter { $0.to > from }.map { LiveCheckGap(from: max($0.from, from), to: $0.to, cause: $0.cause) }
    }

    /// The words from `from` up to `end` (not including a word that starts there).
    public func words(from: Double, before end: Double) -> [LiveCheckWord] {
        words(from: from).filter { $0.start < end }
    }
}
