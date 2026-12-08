import Foundation

/// A finished meeting as quoted data (design 2026-12-08 §4, §6): the blocks
/// "Your prompt" sends to the summary provider and "Send to my agent" sends
/// to T3. The fencing is Check that's (`LiveCheckPrompt`): a per-message
/// code in the fence lines, `| ` before every quoted line, the code taken out
/// of the text and runs of `<`/`>` neutralized, so nothing anyone said or
/// wrote can close a block or pass for Kleoth's words.
///
/// Built from the SHAREABLE meeting only (`AfterMeetingMeeting.shareable`):
/// addresses become their local part; no calendar notes, ids, cost or
/// personal context.
public enum AfterMeetingQuoted {
    public struct Built: Sendable, Equatable {
        /// The fenced blocks: MEETING, SUMMARY, TRANSCRIPT (when there is one).
        public var text: String
        /// What was left out to fit, in a sentence (the message carries it
        /// after the blocks, the answer file names it); nil when nothing was.
        public var cut: String?
    }

    /// The most of the summary's Markdown that goes in.
    static let summaryLimit = 40_000

    /// `meeting` as blocks within `budget` UTF-16 units (T3 counts that way;
    /// for the providers it is a safe overestimate). The transcript gives way
    /// first: its middle lines are left out, its first and last kept, and the
    /// cut is marked inside the block and named in `cut`. Only when even the
    /// meeting and the summary do not fit is the summary shortened too.
    public static func blocks(_ meeting: AfterMeetingMeeting, code: String, budget: Int) -> Built {
        let meeting = meeting.shareable
        let factsBlock = block("MEETING", facts(meeting), code: code)
        var metadata = meeting.metadata
        metadata.title = meeting.title
        var summary = MarkdownRenderer.render(summary: meeting.summary, transcript: Transcript(utterances: []),
                                              metadata: metadata, includeTranscript: false)
        summary = LiveCheckPrompt.capped(summary.trimmingCharacters(in: .whitespacesAndNewlines), at: summaryLimit)
        let lines = meeting.transcript.map(MeetingStore.transcriptLines)?
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? []

        var summaryBlock = block("SUMMARY", summary, code: code)
        let separators = 4    // the blank lines between blocks
        let transcriptFences = lines.isEmpty ? 0
            : LiveCheckPrompt.open("TRANSCRIPT", code: code).utf16.count + LiveCheckPrompt.close("TRANSCRIPT", code: code).utf16.count + 2
        var room = budget - factsBlock.utf16.count - summaryBlock.utf16.count - separators - transcriptFences
        if room < noteReserve, !lines.isEmpty || room < 0 {
            // Not even the summary fits with a transcript: the transcript goes
            // whole, and the summary is shortened when it must.
            let summaryRoom = budget - factsBlock.utf16.count - separators - noteReserve - 200
            if summaryBlock.utf16.count > summaryRoom {
                summaryBlock = block("SUMMARY", String(summary.prefix(max(0, summaryRoom - 200))) + "\n[cut to fit]", code: code)
            }
            let cut = lines.isEmpty ? nil
                : "Kleoth left out the whole transcript (\(lines.count) lines) to fit the size limit."
            return Built(text: [factsBlock, summaryBlock].joined(separator: "\n\n"), cut: cut)
        }
        guard !lines.isEmpty else {
            return Built(text: [factsBlock, summaryBlock].joined(separator: "\n\n"), cut: nil)
        }

        let quotedLines = lines.map { LiveCheckPrompt.quoted($0, code: code) }
        let total = quotedLines.reduce(0) { $0 + $1.utf16.count + 1 }
        var kept: [String]
        var cut: String?
        if total <= room {
            kept = quotedLines
        } else {
            room -= noteReserve
            var head = 0, tail = 0, used = 0
            var fromHead = true
            while head + tail < quotedLines.count {
                let index = fromHead ? head : quotedLines.count - 1 - tail
                let cost = quotedLines[index].utf16.count + 1
                guard used + cost <= room else { break }
                used += cost
                if fromHead { head += 1 } else { tail += 1 }
                fromHead.toggle()
            }
            let first = head + 1, last = quotedLines.count - tail
            let range = first == last ? "line \(first)" : "lines \(first)–\(last)"
            cut = "Kleoth left out \(range) of \(quotedLines.count) of the transcript (its middle) to fit the size limit."
            kept = Array(quotedLines[0..<head]) + [">>> LEFT OUT: \(range) of \(quotedLines.count)"]
                + Array(quotedLines[(quotedLines.count - tail)...])
        }
        let transcriptBlock = ([LiveCheckPrompt.open("TRANSCRIPT", code: code)] + kept
                               + [LiveCheckPrompt.close("TRANSCRIPT", code: code)]).joined(separator: "\n")
        return Built(text: [factsBlock, summaryBlock, transcriptBlock].joined(separator: "\n\n"), cut: cut)
    }

    /// Room kept for the left-out marker inside the block.
    static let noteReserve = 120

    /// The facts lines: title, date, start, length, people, language, link.
    static func facts(_ meeting: AfterMeetingMeeting) -> String {
        var lines = ["Title: \(meeting.title)", "Date: \(meeting.date)"]
        if let started = meeting.startedAtText { lines.append("Started: \(started)") }
        if let seconds = meeting.durationSeconds, seconds > 0 { lines.append("Length: \(max(1, Int((seconds / 60).rounded()))) min") }
        if !meeting.participants.isEmpty { lines.append("People: \(meeting.participants.joined(separator: ", "))") }
        if let language = meeting.languageCode { lines.append("Language: \(language)") }
        lines.append("Kleoth link: \(meeting.link)")
        return lines.joined(separator: "\n")
    }

    static func block(_ kind: String, _ text: String, code: String) -> String {
        [LiveCheckPrompt.open(kind, code: code), LiveCheckPrompt.quoted(text, code: code),
         LiveCheckPrompt.close(kind, code: code)].joined(separator: "\n")
    }
}
