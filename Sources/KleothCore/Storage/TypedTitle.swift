import Foundation

/// A title being typed, or one that waits because it couldn't be saved, and the title it is meant to replace. It is written only over
/// that one: a title somebody gave the meeting meanwhile, on another Mac, stays. What a summary gave it isn't somebody's.
public struct TypedTitle: Sendable, Equatable {
    public enum Verdict: Equatable, Sendable { case write, nothing, keepTheOther }

    /// As it is in the field.
    public private(set) var text: String
    /// The title it replaces, as `clean` makes it.
    public private(set) var was: String
    private var isTouched = false
    /// While a job runs on the meeting: the file still had `was` when it began.
    private var isOurJob = false

    public init(over title: String) {
        text = title
        was = Self.clean(title)
    }

    /// As every title is written and compared.
    public static func clean(_ title: String) -> String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What is written.
    public var title: String { Self.clean(text) }

    public mutating func type(_ text: String) {
        self.text = text
        isTouched = true
    }

    /// There is something to save.
    public var isChanged: Bool { isTouched && !title.isEmpty && title != was }

    /// It is in the file now.
    public mutating func saved() {
        was = title
        isTouched = false
    }

    /// `file`: the title in `meta.json`, nil when it can't be read.
    public mutating func jobBegan(file: String?) { isOurJob = file.map(Self.clean) == was }

    /// What the job made of the title is what the typed one replaces. Not if it had been changed before: that wasn't the job.
    public mutating func jobEnded(file: String?) {
        if isOurJob, let file {
            // The spaces in the field stay: the user may be typing on.
            if !isTouched, Self.clean(file) != title { text = file }
            was = Self.clean(file)
        }
        isOurJob = false
    }

    /// `summary`: the title in `summary.json`.
    public func verdict(file: String, summary: String?) -> Verdict {
        let file = Self.clean(file)
        guard isTouched, !title.isEmpty, title != file else { return .nothing }
        // `isOurJob`: Kleoth quits before the job is done. A title it has now is from that job.
        if file == was || isOurJob { return .write }
        // The command line tool, or another Mac, summarized it.
        return MeetingNaming.isReplaceableTitle(was) && file == summary.map(Self.clean) ? .write : .keepTheOther
    }
}
