import Foundation
import Testing
@testable import KleothCore

@Suite struct DictationListingTests {
    private static let long = Array(repeating: "word", count: 30).joined(separator: " ")

    private static func entry(_ id: String = "a", at timestamp: String = "2026-12-22T09:00:00Z", raw: String = long, text: String? = nil,
                              app: String? = "Safari", bundle: String? = "com.apple.Safari", language: String? = "rus", seconds: Double? = 19,
                              model: String? = "some/model", fellBack: String?? = .none, method: DictationInsertMethod = .paste,
                              field: String? = nil, replaced: String? = nil) -> DictationLogEntry {
        DictationLogEntry(id: id, timestamp: timestamp, appBundleId: bundle, appName: app, language: language, rawText: raw, polishedText: text ?? raw,
                          usedRawFallback: fellBack != nil, fallbackReason: fellBack ?? nil, transcriptionModel: "scribe_v2", polishModel: model,
                          durationSeconds: seconds, insertMethod: method, fieldContext: field, replacedText: replaced)
    }

    static let lines: [(DictationLogEntry, String)] = [
        (entry(), "19 seconds · cleaned up · Russian · Safari"),
        (entry(raw: "six words are not many here", app: "Notes", bundle: "com.apple.Notes", language: "eng", seconds: 1, model: nil),
         "1 second · left as heard: under 24 words · English · Notes"),
        (entry(app: nil, bundle: "ru.keepcoder.Telegram", language: "eng", seconds: 125, model: nil), "2 minutes 5 seconds · left as heard: a chat app · English"),
        (entry(fellBack: "The AI didn't answer."), "19 seconds · left as heard: The AI didn't answer · Russian · Safari"),
        (entry(fellBack: .some(nil)), "19 seconds · left as heard · Russian · Safari"),
        // Nobody asked for it to be cleaned up then: no reason is known.
        (entry(model: nil), "19 seconds · left as heard · Russian · Safari"),
        (entry(field: "merged"), "19 seconds · cleaned up · merged with the selection · Russian · Safari"),
        (entry(raw: "short", model: nil, field: "merged"), "19 seconds · left as heard · merged with the selection · Russian · Safari"),
        (entry(field: "appended"), "19 seconds · cleaned up · added after the selection · Russian · Safari"),
        (entry(field: "replaced"), "19 seconds · cleaned up · replaced the selection · Russian · Safari"),
        (entry(fellBack: "The selection changed.", field: "selection_changed"), "19 seconds · the selection had changed · Russian · Safari"),
        (entry(field: "cursor"), "19 seconds · cleaned up · Russian · Safari"),
        (entry(field: "reference"), "19 seconds · cleaned up · Russian · Safari"),
        (entry(field: "of a later version"), "19 seconds · cleaned up · Russian · Safari"),
        (entry(method: .clipboard), "19 seconds · cleaned up · copied, not pasted · Russian · Safari"),
        (entry(app: nil, language: nil, seconds: nil), "cleaned up"),
        (entry(seconds: .infinity), "cleaned up · Russian · Safari"),
    ]

    @Test(arguments: lines.indices) func line(_ index: Int) {
        #expect(DictationListing.line(Self.lines[index].0) == Self.lines[index].1)
    }

    @Test func shortReasonsStandForTheLongOnes() {
        #expect(PolishGate.shortReason("Pasted as heard — messages into chat apps skip the clean-up pass.") == "a chat app")
        #expect(PolishGate.shortReason("Pasted as heard — dictations under 24 words skip the clean-up pass.") == "under 24 words")
        for (raw, style) in [("one", AppStyle.chat), ("one", .compose)] {
            guard case .skip(let reason) = PolishGate.decide(rawText: raw, style: style, alwaysPolish: false) else { Issue.record(); continue }
            #expect(PolishGate.shortReason(reason) != nil)
        }
        #expect(PolishGate.shortReason("Something else.") == nil)
    }

    @Test func textAndWhatWasHeard() {
        #expect(DictationListing.text(Self.entry(raw: "um hello", text: "Hello.")) == "Hello.")
        #expect(DictationListing.heard(Self.entry(raw: "um hello", text: "Hello.")) == "um hello")
        #expect(DictationListing.heard(Self.entry(raw: "Hello.", text: "Hello.")) == nil)
        #expect(DictationListing.text(Self.entry(raw: "Hello.", text: "")) == "Hello.")
        #expect(DictationListing.heard(Self.entry(raw: "Hello.", text: "")) == nil)
        #expect(DictationListing.text(Self.entry(raw: "", text: "")) == "(nothing was heard)")
        #expect(DictationListing.preview(Self.entry(raw: "One.\n\n  Two. ")) == "One. Two.")
    }

    @Test func enginesInTheTooltip() {
        #expect(DictationListing.help(Self.entry()) == "Transcribed in the cloud (scribe_v2), cleaned up with some/model")
        var here = Self.entry(model: nil)
        here.transcriptionModel = "whisperkit-large-v3"
        #expect(DictationListing.help(here) == "Transcribed on this Mac (whisperkit-large-v3)")
        here.transcriptionModel = nil
        #expect(DictationListing.help(here) == nil)
    }

    @Test func filter() {
        let all = [Self.entry("a", raw: "um lamp", text: "Lamp."), Self.entry("b", raw: "fog", app: "Notes"), Self.entry("c", raw: "x", app: nil)]
        func found(_ text: String) -> [String] { DictationListing.matching(all, text).map(\.id) }
        #expect(found("LAMP") == ["a"] && found("um") == ["a"] && found("notes") == ["b"] && found("") == ["a", "b", "c"] && found(" ") == ["a", "b", "c"])
        #expect(found("nothing").isEmpty)
    }

    @Test func days() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-12-22T15:00:00Z")!
        let days = DictationListing.days([
            Self.entry("a", at: "2026-12-22T10:00:00Z"), Self.entry("b", at: "2026-12-22T09:00:00Z"), Self.entry("c", at: "2026-12-21T09:00:00Z"),
            Self.entry("d", at: "2026-12-18T09:00:00Z"), Self.entry("e", at: "2025-12-18T09:00:00Z"), Self.entry("f", at: "?"),
        ], now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(days.map(\.title) == ["Today", "Yesterday", "Friday", "Thursday", "Undated"])
        #expect(days.map(\.date) == ["Tue 22 December", "Mon 21 December", "18 December", "18 December 2025", nil])
        #expect(days.map { $0.entries.map(\.id) } == [["a", "b"], ["c"], ["d"], ["e"], ["f"]])
        #expect(Set(days.map(\.id)).count == 5)
    }

    @Test func failure() {
        let failed = DictationLogEntry.pending(timestamp: "", appBundleId: nil, appName: nil, durationSeconds: 3, audioFileName: "a.m4a", transcriptionError: "No connection.")
        #expect(DictationListing.failure(failed, hasSound: true) == "No connection.")
        #expect(DictationListing.failure(failed, hasSound: false) == "No connection. The sound is gone, so it can't be transcribed again.")
        var silent = failed
        silent.transcriptionError = nil
        #expect(DictationListing.failure(silent, hasSound: true) == "The transcription didn't finish.")
        #expect(DictationListing.failure(Self.entry(), hasSound: false) == nil)
    }

    @Test func spoken() {
        #expect(DictationListing.spoken(Self.entry(raw: "Hello."), time: "10:00") == "10:00, Hello., Safari")
        let failed = DictationLogEntry.pending(timestamp: "", appBundleId: nil, appName: "Notes", durationSeconds: 3, audioFileName: "a.m4a", transcriptionError: "No connection.")
        #expect(DictationListing.spoken(failed, time: nil) == "Not transcribed. No connection., Notes")
    }
}
