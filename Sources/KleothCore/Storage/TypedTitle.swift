import Foundation

/// A title being typed, or one that waits because it couldn't be saved, and the title it is meant to replace. It is written only over
/// that one: a title somebody gave the meeting meanwhile, on another Mac, stays. What a summary gave it isn't somebody's.
public struct TypedTitle: Sendable, Equatable {
    public enum Verdict: Equatable, Sendable { case write, nothing, keepTheOther }

    public private(set) var text: String
    /// The title it replaces.
    public private(set) var was: String
    private var isTouched = false
    /// While a job runs on the meeting: the file still had `was` when it began.
    private var isOurJob = false

    public init(over title: String) {
        text = title
        was = title
    }

    public mutating func type(_ text: String) {
        self.text = text
        isTouched = true
    }

    /// There is something to save.
    public var isChanged: Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isTouched && !text.isEmpty && text != was
    }

    /// It is in the file now.
    public mutating func saved() {
        was = text
        isTouched = false
    }

    /// `file`: the title in `meta.json`, nil when it can't be read.
    public mutating func jobBegan(file: String?) { isOurJob = file == was }

    /// What the job made of the title is what the typed one replaces. Not if it had been changed before: that wasn't the job.
    public mutating func jobEnded(file: String?) {
        if isOurJob, let file {
            was = file
            if !isTouched { text = file }
        }
        isOurJob = false
    }

    /// `summary`: the title in `summary.json`.
    public func verdict(file: String, summary: String?) -> Verdict {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTouched, !text.isEmpty, text != file else { return .nothing }
        if file == was { return .write }
        // The command line tool, or another Mac, summarized it.
        return MeetingNaming.isReplaceableTitle(was) && file == summary?.trimmingCharacters(in: .whitespacesAndNewlines) ? .write : .keepTheOther
    }
}
