import Foundation

/// The find panel's search in dictations and screen recordings, off the main thread: with thousands of them every typed letter would
/// stop the window. What it finds is what `DictationListing.matching` and `ScreenRecordingListing.matching` find.
public actor FindPanelLists {
    /// What the panel shows of them.
    public struct Found: Sendable, Equatable {
        public var dictations: [DictationLogEntry] = []
        public var recordings: [ScreenRecordingItem] = []
        /// All there are.
        public var dictationCount = 0, recordingCount = 0
    }

    private var dictations: [DictationLogEntry] = [], recordings: [ScreenRecordingItem] = []
    private var texts: [[PreparedText]] = [], recordingTexts: [[PreparedText]] = []

    public init() {}

    /// Reads the texts once, so that the first letter doesn't wait for it.
    public func prepare(_ dictations: [DictationLogEntry], _ recordings: [ScreenRecordingItem]) {
        if dictations != self.dictations {
            texts = dictations.map { DictationListing.searched($0).map(PreparedText.init) }
            self.dictations = dictations
        }
        if recordings != self.recordings {
            recordingTexts = recordings.map { ScreenRecordingListing.searched($0).map(PreparedText.init) }
            self.recordings = recordings
        }
    }

    /// Nil when the calling task was cancelled: other words were typed.
    public func find(_ words: String, in dictations: [DictationLogEntry], _ recordings: [ScreenRecordingItem]) -> Found? {
        guard !Task.isCancelled else { return nil }
        prepare(dictations, recordings)
        var found = Found()
        let wanted = PreparedText(words)
        for (place, texts) in texts.enumerated() {
            if place % 64 == 0, Task.isCancelled { return nil }
            guard texts.contains(where: { $0.contains(wanted) }) else { continue }
            found.dictationCount += 1
            if found.dictationCount <= 2 { found.dictations.append(dictations[place]) }
        }
        let lowercased = PreparedText(words.lowercased())
        for (place, texts) in recordingTexts.enumerated() {
            if Task.isCancelled { return nil }
            guard texts.contains(where: { $0.containsExactly(lowercased) }) else { continue }
            found.recordingCount += 1
            if found.recordingCount == 1 { found.recordings.append(recordings[place]) }
        }
        return found
    }
}

/// A text that is searched often. `String`'s own search decides, but `NSString`'s is ten times as fast and rules most texts out first.
/// Only among plain letters: with combining marks, joined emoji, ligatures or ß it misses some. It also finds "Å" in "aЯ".
struct PreparedText: @unchecked Sendable {
    private let text: String
    /// Never changed after `init`.
    private let plain: NSString?

    init(_ text: String) {
        self.text = text
        plain = text.utf16.allSatisfy(Self.isPlain) ? NSMutableString(string: text) : nil
    }

    func contains(_ words: PreparedText) -> Bool {
        if let plain, let words = words.plain, plain.range(of: words as String, options: .caseInsensitive).location == NSNotFound { return false }
        return text.range(of: words.text, options: .caseInsensitive) != nil
    }

    /// As `String.contains`. Among plain letters that is the same codes.
    func containsExactly(_ words: PreparedText) -> Bool {
        if let plain, let words = words.plain { return plain.range(of: words as String, options: .literal).location != NSNotFound }
        return text.contains(words.text)
    }

    /// Latin and Cyrillic letters of one code each, digits, and the usual signs.
    private static func isPlain(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x20...0x7E, 0x0A, 0x09, 0xA0, 0xAB, 0xBB, 0xC0...0xDE, 0xE0...0xFF, 0x400...0x45F, 0x2010...0x2027, 0x20AC, 0x2116: true
        default: false
        }
    }
}
