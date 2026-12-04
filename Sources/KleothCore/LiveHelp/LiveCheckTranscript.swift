import Foundation

/// One spoken word on the meeting clock, its side decided (design §11).
/// The session keeps the meeting as words, so a boundary (a chunk's cut, the
/// last press's moment) can fall between any two words of a line.
public struct LiveCheckWord: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var speaker: LiveCheckSpeaker
    public var text: String
    /// The spacing Scribe put before the word ("" = none given).
    public var leading: String

    public init(start: Double, end: Double, speaker: LiveCheckSpeaker, text: String, leading: String = " ") {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.leading = leading
    }
}

/// The tail's words as lines on the meeting clock (design §3.3).
public enum LiveCheckTranscript {
    /// A pause this long inside one speaker's run starts a new line.
    public static let pauseSeconds = 1.2

    /// Groups Scribe tokens into lines: a new line at every change of speaker
    /// and at every pause of ``pauseSeconds``. Audio events ("(laughs)") are
    /// dropped. Token times are relative to the uploaded audio; `offset` puts
    /// them on the meeting clock. Words that START before `keepFrom` (meeting
    /// clock) were sent by the previous press and are dropped.
    ///
    /// - Parameter speaker: the side a token's `speakerId` stands for.
    public static func lines(
        words: [ScribeWord],
        offset: Double,
        keepFrom: Double,
        speaker: (ScribeWord) -> LiveCheckSpeaker
    ) -> [LiveCheckLine] {
        lines(self.words(words, offset: offset, speaker: speaker).filter { $0.start >= keepFrom })
    }

    /// Scribe tokens as words on the meeting clock, in their order: audio
    /// events dropped, a spacing token kept as the next word's `leading`, a
    /// token without a time joined to the word before it.
    public static func words(_ tokens: [ScribeWord], offset: Double, speaker: (ScribeWord) -> LiveCheckSpeaker) -> [LiveCheckWord] {
        var words: [LiveCheckWord] = []
        var spacing = ""
        for token in tokens {
            let kind = token.type ?? "word"
            if kind == "audio_event" { continue }
            if kind == "spacing" {
                spacing += token.text
                continue
            }
            guard let start = token.start.map({ $0 + offset }) else {
                if !words.isEmpty { words[words.count - 1].text += spacing + token.text }
                spacing = ""
                continue
            }
            let end = (token.end.map { $0 + offset }) ?? start
            words.append(LiveCheckWord(start: start, end: end, speaker: speaker(token), text: token.text, leading: spacing))
            spacing = ""
        }
        return words
    }

    /// Words in time order as lines: a new line at every change of speaker
    /// and at every pause of ``pauseSeconds``.
    public static func lines(_ words: [LiveCheckWord]) -> [LiveCheckLine] {
        var lines: [LiveCheckLine] = []
        var current: (start: Double, speaker: LiveCheckSpeaker, text: String, end: Double)?

        func flush() {
            if let line = current {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { lines.append(LiveCheckLine(start: line.start, speaker: line.speaker, text: text)) }
            }
            current = nil
        }

        for word in words {
            if let line = current, line.speaker == word.speaker, word.start - line.end < pauseSeconds {
                // A spacing token may be missing between two words.
                current!.text += word.leading.isEmpty ? " " : word.leading
                current!.text += word.text
                current!.end = word.end
            } else {
                flush()
                current = (word.start, word.speaker, word.text, word.end)
            }
        }
        flush()
        return lines
    }

    /// Lines from words attributed You/Them by `speakerId` (`ChannelAttribution`'s
    /// `speaker_0` = You, anything else = Them).
    public static func lines(attributedWords words: [ScribeWord], offset: Double, keepFrom: Double, youId: String = "speaker_0") -> [LiveCheckLine] {
        lines(words: words, offset: offset, keepFrom: keepFrom) { $0.speakerId == youId ? .you : .them }
    }

    /// Two lanes transcribed apart: the mic's words are You, the system's Them,
    /// merged in time order.
    public static func lines(micWords: [ScribeWord], systemWords: [ScribeWord], offset: Double, keepFrom: Double) -> [LiveCheckLine] {
        let mic = lines(words: micWords, offset: offset, keepFrom: keepFrom) { _ in .you }
        let system = lines(words: systemWords, offset: offset, keepFrom: keepFrom) { _ in .them }
        return (mic + system).enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
    }
}

/// Which part of the call a press sends (design §3.3, decision 3; §11).
/// Press-only: the last `window` seconds, minus what an earlier press of the
/// same meeting sent. With background transcription: everything the thread
/// has not had yet, from the meeting's start, of which the press itself
/// transcribes only what the background has not reached.
public struct LiveCheckLedger: Sendable, Equatable {
    /// The meeting clock up to which the thread has the transcript.
    public private(set) var sentThrough: Double?
    /// Presses whose message reached the thread.
    public private(set) var sentChecks: Int = 0

    /// Audio before the cut that is transcribed again, so a word split by the
    /// previous press's end is heard whole (and dropped if it started before).
    public static let overlapSeconds = 1.5
    /// Less new audio than this is "nothing new".
    public static let minimumNewSeconds = 2.0

    public init(sentThrough: Double? = nil, sentChecks: Int = 0) {
        self.sentThrough = sentThrough
        self.sentChecks = sentChecks
    }

    public struct Plan: Sendable, Equatable {
        /// This press's number (1 = the first message, the seed).
        public var number: Int
        /// The audio to transcribe, meeting clock.
        public var audioStart: Double
        public var audioEnd: Double
        /// Words starting before this were sent already.
        public var keepFrom: Double
        /// The press this one continues (it covered part of the window).
        public var continues: Int?
        /// Enough new audio to transcribe.
        public var hasNewAudio: Bool
        /// Where the message's transcript starts, when that is not
        /// `keepFrom`: with background transcription, the thread gets every
        /// line since the last answered press (the whole meeting on the first),
        /// most of it already transcribed.
        public var sendFrom: Double? = nil

        /// Where the message's transcript starts.
        public var messageFrom: Double { sendFrom ?? keepFrom }
    }

    public func plan(now: Double, windowSeconds: Double) -> Plan {
        let windowStart = max(0, now - windowSeconds)
        var keepFrom = windowStart
        var audioStart = windowStart
        var continues: Int?
        if let sent = sentThrough, sent > windowStart {
            keepFrom = min(sent, now)
            audioStart = max(windowStart, keepFrom - Self.overlapSeconds)
            continues = sentChecks
        }
        return Plan(
            number: sentChecks + 1,
            audioStart: audioStart,
            audioEnd: now,
            keepFrom: keepFrom,
            continues: continues,
            hasNewAudio: now - keepFrom >= Self.minimumNewSeconds
        )
    }

    /// A press with background transcription on, or once the meeting's text
    /// was kept that way (design §11). The thread gets every line from where
    /// it stopped (the meeting's start, for its first press); the press
    /// transcribes from `heardThrough` (where the kept text ends) to `now`,
    /// with the usual overlap before it, as far back as the ring still holds
    /// (`oldestHeld`, the oldest moment safe to read). Never the window: audio
    /// the ring holds is never left out. Only what lies between `heardThrough`
    /// and `oldestHeld` is lost (a gap).
    public func plan(now: Double, oldestHeld: Double, heardThrough: Double) -> Plan {
        let held = min(now, max(0, oldestHeld))
        let keepFrom = min(now, max(heardThrough, held))
        let audioStart = max(held, keepFrom - Self.overlapSeconds)
        return Plan(
            number: sentChecks + 1,
            audioStart: min(audioStart, keepFrom),
            audioEnd: now,
            keepFrom: keepFrom,
            continues: sentThrough == nil ? nil : sentChecks,
            hasNewAudio: now - keepFrom >= Self.minimumNewSeconds,
            sendFrom: min(sentThrough ?? 0, now)
        )
    }

    /// The message carrying `plan` reached the thread.
    public mutating func commit(_ plan: Plan) {
        sentThrough = max(sentThrough ?? 0, plan.audioEnd)
        sentChecks = max(sentChecks, plan.number)
    }
}

/// The agent's reply split for the card (design §3.5, decision 6): the last
/// line starting `Say:` large, the lines before it small. A reply without
/// `Say:` is shown whole.
public struct LiveCheckAnswer: Sendable, Equatable {
    public var say: String?
    public var detail: String
    public var full: String

    public init(reply: String) {
        full = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = full.components(separatedBy: .newlines)
        guard let index = lines.lastIndex(where: { Self.sayText($0) != nil }), let first = Self.sayText(lines[index]) else {
            say = nil
            detail = full
            return
        }
        // A Say: that wraps onto the next line or two is still the Say:.
        let rest = lines[(index + 1)...].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var spoken = first
        if !rest.isEmpty, rest.count <= 2 { spoken += " " + rest.joined(separator: " ") }
        say = Self.plain(spoken)
        detail = lines[..<index].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.count > 2 { detail += (detail.isEmpty ? "" : "\n") + rest.joined(separator: "\n") }
    }

    /// The text after `Say:` on a line that starts with it, allowing for
    /// markdown around it (`**Say:**`, `> Say:`, `- Say:`); nil otherwise.
    static func sayText(_ line: String) -> String? {
        var text = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["> ", "- ", "* ", "**", "__", "*", "_"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            text = text.trimmingCharacters(in: .whitespaces)
        }
        guard text.lowercased().hasPrefix("say:") else { return nil }
        text.removeFirst(4)
        for marker in ["**", "__", "*", "_"] where text.hasPrefix(marker) { text.removeFirst(marker.count) }
        let spoken = text.trimmingCharacters(in: .whitespaces)
        return spoken.isEmpty ? nil : spoken
    }

    /// Markdown emphasis and code ticks out, quotes around the whole line off.
    static func plain(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
        for (open, close) in [("\"", "\""), ("“", "”"), ("«", "»")] where out.count > 2 && out.hasPrefix(open) && out.hasSuffix(close) {
            out = String(out.dropFirst().dropLast())
        }
        return out
    }
}
