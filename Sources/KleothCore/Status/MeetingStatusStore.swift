import Foundation

/// The step of a meeting that failed.
public enum MeetingFailureStep: String, Codable, Sendable, CaseIterable {
    case summary, transcription, audio

    public var title: String {
        switch self {
        case .summary: return "Summary failed"
        case .transcription: return "Transcription failed"
        case .audio: return "Problem with the sound"
        }
    }

    /// The file the step makes: a newer one means the failure is over.
    var product: String {
        self == .summary ? "summary.json" : "transcript.json"
    }
}

/// Which transcription failed, so Try Again repeats that one.
public enum MeetingEngine: String, Codable, Sendable {
    case onDevice = "on_device"
    case cloud
}

public struct MeetingFailure: Codable, Sendable, Equatable {
    public var step: MeetingFailureStep
    public var message: String
    public var engine: MeetingEngine?
    /// Whole seconds on disk.
    public var at: Date
    public var dismissedAt: Date?
    /// The step was held back, nothing went wrong: `MeetingProblem.receiverChanged`.
    /// Only true is stored.
    public var notSent: Bool?

    public init(step: MeetingFailureStep, message: String, engine: MeetingEngine? = nil, at: Date, dismissedAt: Date? = nil,
                notSent: Bool? = nil) {
        self.step = step
        self.message = message
        self.engine = engine
        self.at = at
        self.dismissedAt = dismissedAt
        self.notSent = notSent
    }

    public static let notSentTitle = "Summary not sent"

    var wasHeldBack: Bool { step == .summary && notSent == true }
    var title: String { wasHeldBack ? Self.notSentTitle : step.title }
}

/// A meeting's `status.json`, decoded.
public struct MeetingStatus: Sendable, Equatable {
    public var failure: MeetingFailure?
    /// `"mic"` is in `missing_lanes`.
    public var microphoneMissing: Bool
    /// `outdated_summary`: `summary.json` is from an earlier transcript than
    /// `transcript.json`. No file date says so: relabelling or copying a
    /// meeting makes a good pair look like one, renaming a speaker hides a bad one.
    public var outdatedSummary: Bool

    public init(failure: MeetingFailure? = nil, microphoneMissing: Bool = false, outdatedSummary: Bool = false) {
        self.failure = failure
        self.microphoneMissing = microphoneMissing
        self.outdatedSummary = outdatedSummary
    }
}

/// Reads and writes a meeting's `status.json` (redesign §5.2): its last
/// failure, the microphone that was not recorded, and a summary from an earlier
/// transcript. The app records a failure; the core and the CLI only remove one
/// or keep it current. Every
/// read-modify-write holds `.status.lock`, changes only its own keys, and
/// never goes through a link or over a file it can't read.
public struct MeetingStatusStore: Sendable {
    public static let fileName = "status.json", lockName = ".status.lock", messageLimit = 300

    public enum Failure: Error, Equatable {
        /// Something is at `status.json` that is not a file with a JSON object.
        case unreadable
    }

    private static let microphone = "mic", outdatedSummary = "outdated_summary"

    public init() {}

    /// What the folder says, without a failure its step's file has outdated.
    public func load(in dir: URL) -> MeetingStatus {
        guard let object = try? Self.object(in: dir) else { return MeetingStatus() }
        var failure = Self.failure(in: object)
        if let found = failure, let made = Self.productSecond(of: found.step, in: dir), made > found.at { failure = nil }
        return MeetingStatus(failure: failure, microphoneMissing: Self.lanes(in: object).contains { $0 as? String == Self.microphone },
                             outdatedSummary: object[Self.outdatedSummary] as? Bool == true)
    }

    /// Replaces the failure there was.
    public func recordFailure(_ step: MeetingFailureStep, message: String, engine: MeetingEngine? = nil,
                              notSent: Bool = false, at: Date, in dir: URL) throws {
        let message = AfterMeetingText.scrubbedLastLine(of: message, limit: Self.messageLimit) ?? "No reason given."
        let failure = try Self.encoded(MeetingFailure(step: step, message: message, engine: engine, at: at,
                                                      notSent: notSent ? true : nil))
        try change(in: dir) { $0["failure"] = failure }
    }

    /// A new transcript is saved and its summary starts: what stays when the
    /// app quits before the end. The saved summary removes it (`MeetingStore.save`).
    public func recordSummaryStart(at: Date, in dir: URL) throws {
        let old = MeetingFiles.regularFile(dir.appendingPathComponent(MeetingFailureStep.summary.product)) != nil
        try recordFailure(.summary, message: "Stopped before the \(old ? "new " : "")summary was written.", at: at, in: dir)
    }

    /// `MeetingStore` sets it with a new transcript over an old summary, and
    /// clears it with a new summary, another version or no transcript. Kleoth
    /// 0.9.1 and older knows nothing of it: a rerun there marks nothing, and a
    /// summary written there leaves the mark until the next one here.
    public func setOutdatedSummary(_ outdated: Bool, in dir: URL) throws {
        if !outdated, !load(in: dir).outdatedSummary { return }
        try change(in: dir) { $0[Self.outdatedSummary] = outdated ? true : nil }
    }

    public func recordMissingMicrophone(in dir: URL) throws {
        try change(in: dir) { object in
            let lanes = Self.lanes(in: object)
            guard !lanes.contains(where: { $0 as? String == Self.microphone }) else { return }
            object["missing_lanes"] = lanes + [Self.microphone]
        }
    }

    public func dismissFailure(at: Date, in dir: URL) throws {
        try change(in: dir) { object in
            guard var failure = Self.failure(in: object) else { return }
            failure.dismissedAt = at
            try Self.update(&object, with: failure)
        }
    }

    /// Removes the failure when it is one of `steps`; a step this version
    /// doesn't know stays. A folder without one gets no lock file.
    public func clearFailure(_ steps: Set<MeetingFailureStep> = Set(MeetingFailureStep.allCases), in dir: URL) throws {
        func applies(_ object: [String: Any]) -> Bool {
            steps.contains { $0.rawValue == (object["failure"] as? [String: Any])?["step"] as? String }
        }
        guard let object = try? Self.object(in: dir), applies(object) else { return }
        try change(in: dir) { if applies($0) { $0["failure"] = nil } }
    }

    /// A version's own summary failure comes back with it, instead of the
    /// summary failure there was. A failure of the transcription or the sound
    /// is the whole meeting's: it stays, and there is room for one.
    public func replaceSummaryFailure(_ failure: MeetingFailure?, in dir: URL) throws {
        try clearFailure([.summary], in: dir)
        guard let failure else { return }
        let value = try Self.encoded(failure)
        try change(in: dir) { if $0["failure"] == nil { $0["failure"] = value } }
    }

    /// After a rewrite that made nothing new: `failure` gets the date of its
    /// step's file, so it still counts. Nothing when another one is stored now.
    public func keepFailure(_ failure: MeetingFailure, in dir: URL) throws {
        guard let made = Self.productSecond(of: failure.step, in: dir), made > failure.at else { return }
        try change(in: dir) { object in
            guard var stored = Self.failure(in: object), stored == failure else { return }
            stored.at = made
            try Self.update(&object, with: stored)
        }
    }

    // MARK: - Private

    /// The one write path: reads again under the lock and writes only what
    /// `body` changed. An object with nothing left in it is no file. The folder
    /// keeps its date: History orders a meeting with no start time by it.
    private func change(in dir: URL, _ body: (inout [String: Any]) throws -> Void) throws {
        let folderModified = (try? FileManager.default.attributesOfItem(atPath: dir.path))?[.modificationDate]
        defer {
            if let folderModified {
                try? FileManager.default.setAttributes([.modificationDate: folderModified], ofItemAtPath: dir.path)
            }
        }
        let lock = AfterMeetingLock(dir.appendingPathComponent(Self.lockName), wait: true)
        defer { lock?.release() }
        let before = try Self.object(in: dir) ?? [:]
        var object = before
        try body(&object)
        guard !NSDictionary(dictionary: object).isEqual(to: before) else { return }
        let url = dir.appendingPathComponent(Self.fileName)
        if object.keys.allSatisfy({ $0 == "version" }) {
            try FileManager.default.removeItem(at: url)
            return
        }
        if object["version"] == nil { object["version"] = 1 }
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: url, options: .atomic)
    }

    /// The file's object, nil when nothing is there.
    private static func object(in dir: URL) throws -> [String: Any]? {
        let url = dir.appendingPathComponent(fileName)
        var info = stat()
        if lstat(url.path, &info) != 0, errno == ENOENT { return nil }
        guard let data = MeetingFiles.read(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        return object
    }

    private static func failure(in object: [String: Any]) -> MeetingFailure? {
        guard let value = object["failure"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? AfterMeetingStore.decoder.decode(MeetingFailure.self, from: data)
    }

    private static func lanes(in object: [String: Any]) -> [Any] {
        object["missing_lanes"] as? [Any] ?? []
    }

    private static func encoded(_ failure: MeetingFailure) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: AfterMeetingStore.encoder.encode(failure)) as? [String: Any] ?? [:]
    }

    /// The stored failure with new values; a key this version doesn't know stays.
    private static func update(_ object: inout [String: Any], with failure: MeetingFailure) throws {
        let stored = object["failure"] as? [String: Any] ?? [:]
        object["failure"] = stored.merging(try encoded(failure)) { $1 }
    }

    /// The whole second the step's file was written in: `at` has no fractions,
    /// and a failure in the same second still counts.
    private static func productSecond(of step: MeetingFailureStep, in dir: URL) -> Date? {
        MeetingFiles.regularFile(dir.appendingPathComponent(step.product))
            .map { Date(timeIntervalSince1970: Double($0.modified.tv_sec)) }
    }
}
