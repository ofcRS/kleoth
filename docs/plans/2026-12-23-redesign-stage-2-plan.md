# Redesign stage 2: faults and words

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** Every meeting says what state it is in and why it failed, also after a restart, and every short text in the
app is true, plain and names who gets what.

**Architecture:** The decisions are pure code in KleothCore: `MeetingCondition` (state and notes from facts),
`MeetingStatusStore` (`status.json`), `SettingsText` (captions as functions of the settings), and small helpers for
speaker names, times, colours and pill bars. The app target only gathers facts and draws. A new `pages` script in
`DemoDirector` draws each state from invented meetings.

**Tech stack:** Swift 6.4, SwiftUI, Swift Testing, bash, bun, ffmpeg. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §8 stage 2, §3.1 to §3.3, §5.2, §6.3, and the state and message texts
in §4.2, §4.5 and §4.8. Line numbers are for `07d2bd4`, the head of stage 1 (PR #59), which lands first. RC means `app/Sources/KleothApp/RecordingController.swift`.

## Global Constraints

- macOS 14.4 for the app, 13 for KleothCore and the `kleoth` tool.
- No layout change outside a row. No new Settings page, sheet or popover (stage 3), no new order on the meeting page
  (stage 4), no list facts or sidebar (stage 6), no menu bar icon change or new popover (stage 8).
- The app is complete after this stage: nothing on screen may point at a page or control that comes later.
- One caption: at most 14 words. If something leaves the Mac: at most 30, naming what goes and to whom. A line never
  says less than what is sent.
- Names on screen: "task", "Not transcribed", "Screen recording" (never "Recording" alone for one), "On-device",
  "Cloud". Stored keys, the CLI, MCP and the Markdown files keep their names. Prompts keep their words.
- `status.json`: failures and the missing microphone are recorded by the app only, never in demo mode. KleothCore and the
  CLI may only remove a failure or keep it current. Never through a link. Unknown keys are kept. No message goes to a log
  as public text.
- Nothing new leaves the Mac. Money only in Settings → Usage. No emojis.
- The repo is public: tests, fixtures and pictures use invented people, companies and hosts only. Never read `~/Kleoth`,
  never run the `kleoth` tools on it, never touch the installed app.
- No UI scripting. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until
  `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- Stage 2 is one release. `CHANGELOG.md` is edited in Task 9 only, one line per change.

## Which texts of §3.3 go in which stage

§3.3 does not say. The rule: a new line that needs "Behind the link" waits for the popover that holds it, which §8 puts
in stage 3. Otherwise a privacy fact would be gone for a release (§1.3).

| Stage | Texts |
|---|---|
| 3 | the ten longest; "Use the text around the cursor", both rows; "Clean-up on this Mac"; "Note" |
| 2 | every other row of "The other captions in Settings", and all of "Texts elsewhere" |

The waiting texts stay as they are, except "action items", which becomes "tasks" in Task 7. Font sizes under 11 pt
(`.caption`, 10 pt on macOS) change with the surface that is rebuilt; here only the state line gets 11 pt.

## Where the code asks for another way

What the owner would see differently is in the table at the end. These are inside only:

- **Rewrites that make nothing new.** Renaming a meeting and switching transcripts write `summary.json` again
  (`MeetingStore.swift:151`, `:273`), and so do the CLI's commands (`Kleoth.swift:417`, `:545`). Its new date would hide a
  real failure. They stop passing files they do not change. Renaming speakers and `relabel` do change the file, so there
  the failure gets the file's date.
- **`missing_lanes` holds only `mic`.** A call without sound and a lost call look the same: the tap delivers silence for
  both, and only the microphone reports a failed write (`Recorder.swift:166`).
- **One more key in `failure`:** `"engine": "cloud"` or `"on_device"`, so Try Again repeats what failed.
- **A job does not touch `status.json` when it starts.** The working state hides the failure. Success removes it, a new
  failure replaces it, and a quit in between keeps the reason.

**Known limits.**

- An older Kleoth, or a copy that gives files a new date, can hide a failure.
- There is one failure per meeting. A newer one replaces it.
- `outdated_summary`: Kleoth 0.9.1 and older ignores it, so a rerun there marks nothing and a summary written there leaves
  the mark. `kleoth summarize` during a rerun in the app can remove it. A `status.json` that is broken or a link can't hold it.
- A microphone that lost some of its sound says so until Kleoth quits. After a quit or crash only an empty one is known.
- A start that fails by shortcut shows in the popover and the History window. The pill stays silent (§6.3 allows two
  changes to it), and the dot in the menu bar comes in stage 8.

## Review Focus

1. **A failure and its file in the same second.** `at` has whole seconds, file dates have fractions. The failure must
   still show. Pinned by `MeetingStatusStoreTests.aFailureInTheSameSecondAsItsFileStillCounts` (Task 1).
2. **Quitting while a retry runs, or renaming after a failed summary.** The reason must still be there. Pinned by
   `MeetingStoreStatusTests.aRenameKeepsTheFailure` and `onlyASaveRemovesAFailure` (Task 1).
3. **A `status.json` that is broken, a link, or from a newer Kleoth.** It is left as it is; the failure shows for this
   launch. Pinned by `MeetingStatusStoreTests.aFileThatIsNotAnObjectIsNeverWrittenOver`, `aLinkIsNotFollowed`,
   `unknownKeysAndStepsAreKept` (Task 1).
4. **The lost microphone.** Today the start of transcription deletes the message (RC:2141), and a quit or crash never
   makes one. It must stay through the job and a restart. Pinned by
   `MeetingStateTests.aMissingMicrophoneShowsWhileWorkingAndWhenReady`,
   `MeetingStoreStatusTests.savingATranscriptKeepsTheMissingMicrophone` and
   `UnfinishedMeetingRecoveryTests.aMicrophoneIsLostOnlyWhenNothingOfItIsLeft` (Task 1).
5. **A caption when no AI is set up, when it is still being looked up, or with two different ones.** It must not claim a
   receiver that gets nothing, or leave one out. Pinned by `SettingsTextTests.everyReceiverIsNamedAndNoOther` (Task 2).

## Order

| Wave | Tasks | Notes |
|---|---|---|
| 1 | 1, 2, 3, 4 | parallel, each in its own worktree; no file in common |
| 2 | 5 (after 1), 7 (after 2 and 4) | parallel; no file in common |
| 3 | 6 (after 2, 4, 5) | may run beside 7; no file in common |
| 4 | 8 (after 6 and 7), then 9, then 10 | in order |

One builder alone: 1 to 10 in order. Branch `feature/redesign-2-words` from `main` after stage 1 is merged; worktree
branches merge into it wave by wave.

---

### Task 1: State and `status.json` in KleothCore

**Files:**
- Create: `Sources/KleothCore/Status/MeetingCondition.swift`, `MeetingStatusStore.swift`, `MeetingProblem.swift`
- Modify: `Sources/KleothCore/Storage/MeetingStore.swift:34-75` (`save`), `:151-181` (`renameMeeting`), `:273-363`
  (`activateVariant`), `:381-406` (`removeTranscription`), `:446` (`replaceRawTranscript`)
- Modify: `Sources/KleothCore/Pipeline/MeetingPipeline.swift:33-130`
- Modify: `Sources/kleoth/Kleoth.swift:417` (summarize), `:545` (rename)
- Modify: `app/Sources/KleothCapture/UnfinishedMeetingRecovery.swift:110` (new function), `:280-303`
- Test: `Tests/KleothCoreTests/MeetingStateTests.swift`, `MeetingStatusStoreTests.swift`, `MeetingProblemTests.swift`,
  `MeetingStoreStatusTests.swift`, `MeetingPipelineSummaryTests.swift` (add one),
  `app/Tests/KleothCaptureTests/UnfinishedMeetingRecoveryTests.swift` (add two, beside `:663`)

**Interfaces:**
- Consumes: `MeetingFiles.read(_:)` and `.regularFile(_:)` (`Library/MeetingFiles.swift`), `AfterMeetingLock(_:wait:)`
  (`AfterMeeting/AfterMeetingRecord.swift`), `AfterMeetingText.scrubbedLastLine(of:limit:)` (same file, `:371`),
  `AfterMeetingStore.encoder` and `.decoder`.
- Produces:

```swift
public enum MeetingFailureStep: String, Codable, Sendable, CaseIterable {
    case summary, transcription, audio
    public var title: String        // "Summary failed", "Transcription failed", "Problem with the sound"
    var product: String             // "summary.json"; "transcript.json" for the other two
}
public enum MeetingEngine: String, Codable, Sendable { case onDevice = "on_device", cloud }
public enum MeetingRetry: Sendable, Equatable { case summarize, transcribeOnDevice, transcribeInCloud }
public struct MeetingFailure: Codable, Sendable, Equatable {
    public var step: MeetingFailureStep
    public var message: String
    public var engine: MeetingEngine?
    public var at: Date
    public var dismissedAt: Date?
    public init(step: MeetingFailureStep, message: String, engine: MeetingEngine? = nil, at: Date, dismissedAt: Date? = nil)
}
public struct MeetingStatus: Sendable, Equatable {
    public var failure: MeetingFailure?
    public var microphoneMissing: Bool                                // "mic" in missing_lanes
    public init(failure: MeetingFailure? = nil, microphoneMissing: Bool = false)
}

public struct MeetingStatusStore: Sendable {
    public static let fileName = "status.json", lockName = ".status.lock", messageLimit = 300
    public enum Failure: Error, Equatable { case unreadable }
    public init()
    public func load(in dir: URL) -> MeetingStatus                    // without a failure its file has outdated
    public func recordFailure(_ step: MeetingFailureStep, message: String, engine: MeetingEngine? = nil,
                              at: Date, in dir: URL) throws
    public func recordMissingMicrophone(in dir: URL) throws
    public func dismissFailure(at: Date, in dir: URL) throws
    public func clearFailure(_ steps: Set<MeetingFailureStep> = Set(MeetingFailureStep.allCases), in dir: URL) throws
    /// After a rewrite that made nothing new: `failure` gets the date of its step's file, so it still counts.
    public func keepFailure(_ failure: MeetingFailure, in dir: URL) throws
}

public enum MeetingWork: Sendable, Equatable { case saving, waiting, transcribing, summarizing }
public enum MeetingState: Sendable, Equatable {
    case recording, saving, waiting, transcribing, summarizing, failed(String), notTranscribed, noSummary, ready
    public var words: String?       // nil for ready
    public var isWorking: Bool      // saving, waiting, transcribing, summarizing
}
public struct MeetingNote: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case message, failure, missingMicrophone, damagedLane }
    public var kind: Kind
    public var title: String        // for a row and as the card's first line
    public var detail: String?      // the card's second line
    public var retry: MeetingRetry? // nil = no Try Again
    public init(kind: Kind, title: String, detail: String? = nil, retry: MeetingRetry? = nil)
    public var id: String { "\(kind.rawValue) \(title)" }
}
public struct MeetingFacts: Sendable {
    public init(isRecording: Bool = false, work: MeetingWork? = nil, hasTranscript: Bool, hasSummary: Bool,
                status: MeetingStatus = .init(), message: String? = nil, damagedLanes: String? = nil,
                hidesFailure: Bool = false, hidesLaneNotes: Bool = false)
}
public struct MeetingCondition: Sendable, Equatable {
    public var state: MeetingState
    public var notes: [MeetingNote]
    public init(_ facts: MeetingFacts)
    public var rowText: String?     // state.words, else the first note's title
    public var spoken: String?      // state.words and every note's title, joined with ". "
}

/// What went wrong, and where it is said.
public enum MeetingProblem: Sendable, Equatable {
    case summaryFailed(String)
    case noSummaryAI(ProviderError, picked: Bool, asked: Bool)        // asked: the user clicked Summarize
    case transcriptionFailed(String, MeetingEngine, restored: Bool)   // restored: the old transcript is back
    case transcriptNotPutAway(String, MeetingEngine)
    case stopFailed(String)
    case soundFinishedAfterTranscript
    case passing(String)                                              // true only now, or found again each time

    public enum Outcome: Sendable, Equatable {
        case keep(MeetingFailureStep, String, MeetingEngine?)   // status.json
        case thisLaunch(String)                                  // on the meeting, in memory
        case statusLine(String)
        case nothing
    }
    /// `busy`: another run owns the folder now.
    public func outcome(busy: Bool = false) -> Outcome
}
public enum SoundFinish: Sendable, Equatable {
    case stillUnfinished, transcriptLacksIt, clearAudioFailure, nothing
    /// After a pass over a folder whose stop never finished.
    public init(finishedLane: Bool, lanesLeft: Bool, hasTranscript: Bool)
}

// MeetingStore.save gets one more parameter at the end. false = the same summary with other names in it.
summaryIsNew: Bool = true
// MeetingPipeline.run gets one more parameter at the end.
onPhase: (@Sendable (MeetingPipeline.Phase) -> Void)? = nil    // public enum Phase: Sendable { case transcribing, summarizing }
// KleothCapture
extension UnfinishedMeetingRecovery { public static func microphoneLost(in dir: URL) -> Bool }
```

- [ ] **Step 1: Write the state tests** in `MeetingStateTests.swift`

```swift
@Suite struct MeetingStateTests {
    let at = Date(timeIntervalSince1970: 1_767_607_200)
    func failure(_ step: MeetingFailureStep, engine: MeetingEngine? = nil, dismissed: Bool = false) -> MeetingStatus {
        MeetingStatus(failure: MeetingFailure(step: step, message: "No credit left", engine: engine, at: at, dismissedAt: dismissed ? at : nil))
    }

    @Test func theStateTable() {
        let cases: [(MeetingFacts, MeetingState, String?)] = [
            (.init(isRecording: true, hasTranscript: false, hasSummary: false), .recording, "Recording"),
            (.init(work: .saving, hasTranscript: false, hasSummary: false), .saving, "Saving…"),
            (.init(work: .waiting, hasTranscript: true, hasSummary: true), .waiting, "Waiting"),
            (.init(work: .transcribing, hasTranscript: false, hasSummary: false), .transcribing, "Transcribing…"),
            (.init(work: .summarizing, hasTranscript: true, hasSummary: false), .summarizing, "Writing the summary…"),
            (.init(hasTranscript: false, hasSummary: false), .notTranscribed, "Not transcribed"),
            (.init(hasTranscript: true, hasSummary: false), .noSummary, "No summary"),
            (.init(hasTranscript: true, hasSummary: true), .ready, nil),
            (.init(hasTranscript: true, hasSummary: false, status: failure(.summary)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.transcription)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.audio)), .failed("No credit left"), "No credit left"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.summary)), .notTranscribed, "Not transcribed"),
            (.init(hasTranscript: false, hasSummary: false, status: failure(.transcription, dismissed: true)), .notTranscribed, "Not transcribed"),
        ]
        for (facts, state, words) in cases {
            let condition = MeetingCondition(facts)
            #expect(condition.state == state)
            #expect(condition.state.words == words)
        }
        #expect(MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: failure(.summary, dismissed: true))).notes.isEmpty)
        let hidden = MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: failure(.summary), hidesFailure: true))
        #expect(hidden.state == .noSummary && hidden.notes.isEmpty)
    }

    @Test func aFailedCloudRunOfAReadyMeetingIsANote() {
        let condition = MeetingCondition(.init(hasTranscript: true, hasSummary: true, status: failure(.transcription, engine: .cloud)))
        #expect(condition.state == .ready)
        #expect(condition.notes == [MeetingNote(kind: .failure, title: "Transcription failed", detail: "No credit left", retry: .transcribeInCloud)])
        #expect(condition.rowText == "Transcription failed")
    }

    @Test func tryAgainRepeatsTheStepThatFailed() {
        func retry(_ status: MeetingStatus, transcript: Bool) -> MeetingRetry? {
            MeetingCondition(.init(hasTranscript: transcript, hasSummary: false, status: status)).notes.first?.retry
        }
        #expect(retry(failure(.summary), transcript: true) == .summarize)
        #expect(retry(failure(.summary), transcript: false) == nil)
        #expect(retry(failure(.transcription, engine: .onDevice), transcript: false) == .transcribeOnDevice)
        #expect(retry(failure(.transcription, engine: .cloud), transcript: false) == .transcribeInCloud)
        #expect(retry(failure(.transcription), transcript: false) == nil)
        #expect(retry(failure(.audio), transcript: false) == nil)
    }

    @Test func aMissingMicrophoneShowsWhileWorkingAndWhenReady() {
        let status = MeetingStatus(microphoneMissing: true)
        for work in [MeetingWork.waiting, .transcribing, .summarizing, nil] {
            let condition = MeetingCondition(.init(work: work, hasTranscript: true, hasSummary: true, status: status))
            #expect(condition.notes.map(\.title) == ["Your microphone was not recorded"])
        }
        #expect(MeetingCondition(.init(hasTranscript: true, hasSummary: true, status: status, hidesLaneNotes: true)).notes.isEmpty)
    }

    @Test func workingHidesTheLastFailureAndMessage() {
        let condition = MeetingCondition(.init(work: .waiting, hasTranscript: true, hasSummary: false,
                                               status: failure(.summary), message: "Try again in a minute."))
        #expect(condition.notes.isEmpty)
    }

    @Test func notesComeInOneOrder() {
        var status = failure(.summary)
        status.microphoneMissing = true
        let condition = MeetingCondition(.init(hasTranscript: true, hasSummary: false, status: status,
                                               message: "Try again in a minute.", damagedLanes: "The other side's audio could not be read."))
        #expect(condition.notes.map(\.kind) == [.message, .failure, .missingMicrophone, .damagedLane])
        #expect(condition.spoken == "No credit left. Try again in a minute. Summary failed. Your microphone was not recorded. The other side's audio could not be read")
    }
}
```

  A failure that was not dismissed is always a note too, so the page has its card. `message` and `damagedLanes` become a
  note's `title` with no `detail`. `spoken` drops a title's last full stop before
  it joins.

- [ ] **Step 2: Write the store tests** in `MeetingStatusStoreTests.swift`. Each test makes and removes its own temp
  folder; `at` is a whole second. Helper `touch(_ name:, _ date:)` writes `{}` and sets the modification date.

```swift
@Test func whatIsWrittenIsTheDocumentedShape() throws {
    try store.recordFailure(.transcription, message: "ElevenLabs: no credit left", engine: .cloud, at: at, in: dir)
    try store.recordMissingMicrophone(in: dir)
    let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(object["version"] as? Int == 1)
    #expect(object["missing_lanes"] as? [String] == ["mic"])
    let failure = try #require(object["failure"] as? [String: Any])
    #expect(failure["step"] as? String == "transcription")
    #expect(failure["engine"] as? String == "cloud")
    #expect(failure["message"] as? String == "ElevenLabs: no credit left")
    #expect(failure["at"] as? String == "2026-01-05T10:00:00Z")
    #expect(failure["dismissed_at"] == nil)
    #expect(store.load(in: dir).failure?.at == at)
}
@Test func aFailureOlderThanWhatItsStepMakesIsIgnored() throws {
    for (step, name) in [(MeetingFailureStep.summary, "summary.json"), (.transcription, "transcript.json"), (.audio, "transcript.json")] {
        try store.recordFailure(step, message: "x", at: at, in: dir)
        try touch(name, at.addingTimeInterval(1))
        #expect(store.load(in: dir).failure == nil)
        try touch(name, at.addingTimeInterval(-60))
        #expect(store.load(in: dir).failure?.step == step)
        try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
    }
}
@Test func aFailureInTheSameSecondAsItsFileStillCounts() throws {
    try store.recordFailure(.summary, message: "x", at: at, in: dir)
    try touch("summary.json", at.addingTimeInterval(0.4))
    #expect(store.load(in: dir).failure?.step == .summary)
}
@Test func dismissingIsKept() throws {
    try store.recordFailure(.transcription, message: "x", at: at, in: dir)
    try store.dismissFailure(at: at.addingTimeInterval(5), in: dir)
    #expect(MeetingStatusStore().load(in: dir).failure?.dismissedAt == at.addingTimeInterval(5))
}
@Test func aFileThatIsNotAnObjectIsNeverWrittenOver() throws {
    try Data("[1, 2".utf8).write(to: file)
    #expect(store.load(in: dir) == MeetingStatus())
    #expect(throws: MeetingStatusStore.Failure.unreadable) { try store.recordFailure(.summary, message: "x", at: at, in: dir) }
    try store.clearFailure(in: dir)
    #expect(try Data(contentsOf: file) == Data("[1, 2".utf8))
}
@Test func aLinkIsNotFollowed() throws {
    let target = dir.appendingPathComponent("elsewhere.json")
    try Data(#"{"missing_lanes":[]}"#.utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    #expect(store.load(in: dir) == MeetingStatus())
    #expect(throws: MeetingStatusStore.Failure.unreadable) { try store.recordMissingMicrophone(in: dir) }
    #expect(try Data(contentsOf: target) == Data(#"{"missing_lanes":[]}"#.utf8))
}
@Test func unknownKeysAndStepsAreKept() throws {
    try Data(#"{"version":2,"later":{"a":1},"missing_lanes":["desk"],"failure":{"step":"upload","message":"m","at":"2026-01-05T10:00:00Z"}}"#.utf8).write(to: file)
    #expect(store.load(in: dir).failure == nil)
    try store.recordMissingMicrophone(in: dir)
    try store.clearFailure([.summary], in: dir)
    let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(object["version"] as? Int == 2)
    #expect((object["later"] as? [String: Int]) == ["a": 1])
    #expect(object["missing_lanes"] as? [String] == ["desk", "mic"])
    #expect((object["failure"] as? [String: Any])?["step"] as? String == "upload")
}
@Test func theMessageIsScrubbed() throws {
    try store.recordFailure(.summary, message: "first line\nBearer abc.def failed for wren@example.test", at: at, in: dir)
    let message = try #require(store.load(in: dir).failure?.message)
    #expect(!message.contains("abc.def") && !message.contains("@") && !message.contains("first line"))
    try store.recordFailure(.summary, message: " \n ", at: at, in: dir)
    #expect(store.load(in: dir).failure?.message == "No reason given.")
    try store.recordFailure(.summary, message: "The earlier transcript is back. " + String(repeating: "long ", count: 200), at: at, in: dir)
    let long = try #require(store.load(in: dir).failure?.message)
    #expect(long.count <= 300 && long.hasPrefix("The earlier transcript is back."))
}
@Test func aFailureCanBeKeptAfterARewrite() throws {
    try store.recordFailure(.summary, message: "x", at: at, in: dir)
    let failure = try #require(store.load(in: dir).failure)
    try touch("summary.json", at.addingTimeInterval(3600.5))
    #expect(store.load(in: dir).failure == nil)
    try store.keepFailure(failure, in: dir)
    #expect(store.load(in: dir).failure?.message == "x")
}
@Test func clearingLeavesNoEmptyFileAndNoLockWhereThereWasNone() throws {
    try store.clearFailure(in: dir)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    try store.recordFailure(.summary, message: "x", at: at, in: dir)
    try store.clearFailure([.transcription], in: dir)
    #expect(store.load(in: dir).failure != nil)
    try store.clearFailure([.summary], in: dir)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}
@Test func aFolderThatCannotBeWrittenThrows() throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
    #expect(throws: (any Error).self) { try store.recordFailure(.summary, message: "x", at: at, in: dir) }
}
@Test func twoWritersLoseNothing() throws {
    for _ in 0..<50 {
        try? FileManager.default.removeItem(at: file)
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            if i == 0 { try? store.recordFailure(.summary, message: "x", at: at, in: dir) }
            else { try? store.recordMissingMicrophone(in: dir) }
        }
        #expect(store.load(in: dir).failure != nil && store.load(in: dir).microphoneMissing)
    }
}
```

- [ ] **Step 3: Write the `MeetingStore` tests** in `MeetingStoreStatusTests.swift`. Build the meeting as
  `MeetingStoreRemoveTests.saveTranscribedMeeting` (`:17`) does. After each setup save, set the dates of
  `transcript.json` and `summary.json` one hour before `at`, then record the failure at `at`.

  | Test | Does | Expects |
  |---|---|---|
  | `aNewSummaryClearsOnlyASummaryFailure` | `save(raw: nil, summary: s)` after a `.summary` failure; again after a `.transcription` one | cleared; kept |
  | `aNewTranscriptClearsAnyFailure` | `save(raw: r, summary: nil)` after each step | cleared each time |
  | `onlyASaveRemovesAFailure` | failure, then `archiveActiveVariant`, then `activateVariant` back | the same failure |
  | `aRenameKeepsTheFailure` | `.summary` failure with an old `summary.json`, then `renameMeeting(in:to:)`; again with `save(raw: nil, summary: s, summaryIsNew: false)` | kept both times; the title rename leaves the bytes and date of `summary.json` alone, and `summary.md` has the new title |
  | `switchingTranscriptsKeepsTheFailure` | `.transcription` failure, then `activateVariant` to a tier with a summary | kept; the tier's `summary.json` is byte for byte the archived one |
  | `relabellingKeepsTheFailure` | `.audio` failure, then `replaceRawTranscript(in:with:)` | kept; the date of `transcript.json` is new (the search index needs it) |
  | `removingTheTranscriptionRemovesAnyFailure` | `removeTranscription(in:trash: false)` after each step with a missing microphone; again without `meta.json`; again with a broken `meta.json` (it throws) | failure nil each time, `microphoneMissing` still true |
  | `removingTheTranscriptionTakesEveryVersion` | `replaceRawTranscript`, `archiveActiveVariant`, a new `save`, then `removeTranscription(in:trash: false)` | no `transcript.json`, no `variants/`, no `transcript.before-relabel.json`; the audio is there |
  | `savingATranscriptKeepsTheMissingMicrophone` | `recordMissingMicrophone`, then `save(raw: r, summary: s)` | true |
  | `aSaveMakesNoStatusFile` | any `save` in a folder without `status.json` | neither `status.json` nor `.status.lock` exists |

- [ ] **Step 4: Write `MeetingProblemTests.swift`**

```swift
@Test func whereEachProblemIsSaid() {
    let reason = "No credit\nleft"
    let cases: [(MeetingProblem, MeetingProblem.Outcome)] = [
        (.summaryFailed(reason), .keep(.summary, "No credit left", nil)),
        (.noSummaryAI(.noProvider, picked: false, asked: false), .nothing),
        (.noSummaryAI(.noProvider, picked: false, asked: true), .statusLine("No AI is set up.")),
        (.noSummaryAI(.timedOut, picked: false, asked: false), .nothing),
        (.noSummaryAI(.timedOut, picked: false, asked: true), .keep(.summary, ProviderError.timedOut.localizedDescription, nil)),
        (.noSummaryAI(.timedOut, picked: true, asked: false), .keep(.summary, ProviderError.timedOut.localizedDescription, nil)),
        (.transcriptionFailed(reason, .onDevice, restored: false), .keep(.transcription, "No credit left", .onDevice)),
        (.transcriptionFailed(reason, .cloud, restored: true), .keep(.transcription, "The earlier transcript is back. No credit left", .cloud)),
        (.transcriptNotPutAway(reason, .cloud), .keep(.transcription, "Not started: the saved transcript can't be moved. No credit left", .cloud)),
        (.stopFailed(reason), .keep(.audio, "No credit left", nil)),
        (.soundFinishedAfterTranscript, .keep(.audio, "Part of the sound was finished after the transcript. Transcribe it again to include it.", nil)),
        (.passing("Try again in a minute."), .thisLaunch("Try again in a minute.")),
    ]
    for (problem, outcome) in cases { #expect(problem.outcome() == outcome) }
    #expect(MeetingProblem.noSummaryAI(.timedOut, picked: true, asked: true).outcome(busy: true)
        == .statusLine("Summary failed: \(ProviderError.timedOut.localizedDescription)"))
    #expect(MeetingProblem.passing("Try again in a minute.").outcome(busy: true) == .statusLine("Try again in a minute."))
}
@Test func whatFinishingTheSoundMeans() {
    #expect(SoundFinish(finishedLane: true, lanesLeft: true, hasTranscript: true) == .stillUnfinished)
    #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: true) == .transcriptLacksIt)
    #expect(SoundFinish(finishedLane: true, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
    #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: false) == .clearAudioFailure)
    #expect(SoundFinish(finishedLane: false, lanesLeft: false, hasTranscript: true) == .nothing)
}
```

- [ ] **Step 5: Write the pipeline and recovery tests.** In `MeetingPipelineSummaryTests`, with its stub transcriber and
  chat client: `thePhasesAreReportedInOrder` expects `[.transcribing, .summarizing]` with a summarizer and
  `[.transcribing]` without. In `UnfinishedMeetingRecoveryTests`:
  - `aLeftoverWithOnlyKleothsOwnStatusFilesIsRemoved`: the folder of the test at `:663` plus `status.json` and
    `.status.lock`; the folder is gone. The test at `:679` must still pass.
  - `aMicrophoneIsLostOnlyWhenNothingOfItIsLeft`: `system.m4a` with a tone each time. True with no microphone file, with
    an empty one, and with a `mic.m4a` of 28 bytes (its type box only, as a failed capture left it). False when `mic.m4a`
    holds sound (silence counts), when it is 8 KB and never got its index, when it is 8 KB of other bytes, when another
    file starting with `mic.` has bytes in it (`mic.recording.aac`, `mic.recording.damaged.aac`,
    `mic.before-recovery.m4a`), and when `system.m4a` holds nothing.

- [ ] **Step 6: Run them and see them fail, then implement**

Run: `swift test --filter "MeetingStateTests|MeetingStatusStoreTests|MeetingStoreStatusTests|MeetingProblemTests|MeetingPipelineSummaryTests"`
Expected: does not compile, "cannot find 'MeetingStatusStore' in scope".

Decisions the tests leave open:
  - Write like `AfterMeetingStore.saveUnlocked`: read the raw object again under the lock, change only the keys at hand,
    write atomically. `version` is written as 1 only when it is missing.
  - "Not readable" means: something is at the path (`lstat`), and it is not a regular file with a JSON object.
  - A failure is outdated when `floor(modification time) > at`. `keepFailure` sets `at` to that floor, and does nothing
    when the stored failure is another one.
  - `clearFailure` returns before taking the lock when there is no file. It deletes the file when only `version` is left.
  - `save`: with `raw`, clear any failure. Else with a new summary, clear `.summary`. With `summaryIsNew: false`, load the
    failure before writing and `keepFailure` after. `replaceRawTranscript` does the same for `.transcription` and `.audio`.
    All with `try?`: a status problem never fails a save.
  - `renameMeeting` and the `save` inside `activateVariant` pass `summary: nil` and still pass `summaryMarkdown`. The CLI
    passes `raw: nil` at `:417` and `:545`, and `summaryIsNew: false` at `:545`.
  - `removeTranscription` clears the failure right after the files are gone (`MeetingStore.swift:391`), before it looks
    for `meta.json`.
  - `removeTranscription` also removes `transcript.before-relabel.json` (`relabelBackupName`, `:408`), an older version. It
    does not join `variantArtifacts`: switching versions leaves it where it is.
  - `microphoneLost`: a `mic.m4a` that does not open proves nothing when it is larger than 4,096 bytes.
  - `UnfinishedMeetingRecovery.otherFileNames` leaves both names out, and `removeLeftoverFolder` counts them as removable.

- [ ] **Step 7: Run everything**

Run: `swift build && swift test && swift test --package-path app`
Expected: all pass; the core suite has at least 30 tests more than before.

- [ ] **Step 8: Commit** `git commit -m "Core: one state per meeting, failures kept in status.json"`

---

### Task 2: The texts in KleothCore

**Files:**
- Create: `Sources/KleothCore/Setup/SettingsText.swift`
- Modify: `Sources/KleothCore/Setup/SetupOverview.swift:42-114`,
  `Sources/KleothCore/Connect/AIAppConnector.swift:144`, `Sources/KleothCore/AfterMeeting/AfterMeetingReminders.swift:142`
- Modify: `app/Sources/KleothApp/Views/SettingsOverviewSection.swift:32-43` (the new fact only; Task 7 does the rest)
- Test: `Tests/KleothCoreTests/SettingsTextTests.swift`, `SetupOverviewTests.swift`, `AfterMeetingRemindersTests.swift:121`

**Interfaces:**
- Consumes: `AIProvider`, `ProviderError`, `ProviderFactory.Selection`, `CoverEngine`, `Keyterms.maxTerms`,
  `DictationDefaults.minimumWordsToPolish`.
- Produces the two types below. The app uses them, so every member is `public`; the word is left out here.
- Names inside a sentence: "OpenRouter", "Claude Code", "Codex", "your local server", "Apple's on-device AI", and "your AI"
  for `.unnamed`. A capital at the start of a sentence.

```swift
public enum AIInUse: Sendable, Equatable {
    case unnamed              // still being looked up, or found but not usable now
    case notSetUp             // there is none that can do the task
    case named(AIProvider)
    /// nil: `.unnamed`. Success: its provider. A failure: the pick, if it `supports(task)`, since it gets the text
    /// once it works. Without such a pick, `.noProvider` is `.notSetUp` and any other failure `.unnamed`.
    public init(_ result: Result<ProviderFactory.Selection, ProviderError>?, pick: AIProvider?, for task: AIProvider.Task)
}
public enum SettingsText { … }   // the members below
```

```swift
// Captions
static let dictationShortcut = "Double-tap to go hands-free. Needs Apple's keyboard."
static let shortDictations   // "Off: under \(minimumWordsToPolish) words and in chats, the text stays as heard."
static let accessibility = "Needed to hear the shortcut and paste."
static let shortcutSilent = "Still silent? Quit and reopen Kleoth."
static let fnKey = "If fn opens emoji, set \"Press 🌐 key to\" to Do Nothing."
static let keptSound = "Sound kept if the background falls behind. Older sound is left out."
static let shortcutTaken = "Also the record shortcut. Pick another."
static let agentMachine = "Where your agent runs, and its project."
static let agentMachineShared = "Where your agent runs, and its project. Shared with Check that."
static let webhookAddress = "https, or http on this Mac."
static let webhookSecret = "Signs each request. Kept in your Keychain."
static let promptTurnOn = "Runs on every meeting after its summary."
static let noteFolder = "Each meeting's note goes here."
static let commandFile = "A script or program to run after each meeting."
static let onDeviceModel = "Runs on this Mac. Downloaded once, 626 MB."
static let language = "Pick one if the guess is wrong."
static let coversOff = "Draws a picture for each meeting."
static let randomLook = "Skips the last two looks and prefers the ones you rate well."
static let peopleFiles = "Writes a file for each person in your calendar. Your notes stay."
static let previewEmpty = "Nothing to send."
static let previewSample = "A sample. Nothing was sent."
static let keys = "Kept in your Keychain, never logged."
static let usage = "Totals of your accounts. Covers and Your prompt are added up by Kleoth."
static let usageWithoutKey = "Add a key to see usage."
static let outputFolder = "Each meeting has its own folder."
static let microphone = "For everything Kleoth records. Automatic follows macOS."
static let updates = "Asks before it installs, and waits for recordings to finish."
static let screenRecording = "macOS may ask again each month. A Bluetooth headset sounds worse while recording."
static let screenRecordingNotAllowed = "Allow it, then quit and reopen Kleoth."
static let temporaryCopy = "Move Kleoth to Applications first."
static let noTool = "This build has no `kleoth` tool."
static let askInNewSession = "Ask in a new session."
static let pasteJSON = "Paste it into the app's MCP settings."
static let noMeetings = "No meetings yet."
static let worksOffline = "Transcribes on this Mac. After the first time, no internet needed."
static func coverEngine(_ engine: CoverEngine) -> String
// codex "Uses your ChatGPT plan." openRouter "Billed to OpenRouter." localServer "Drawn on your server."

// Something leaves the Mac
static let backgroundTranscription = "Sends the whole call's sound to ElevenLabs, also when you never press."
static let welcome = "Records meetings and transcribes them on this Mac. For a summary, the transcript goes to your AI."
static let tryAgainCloud = "Sends the sound to ElevenLabs again."
static func namesAndSpellings(_ ais: [AIInUse]) -> String   // the summary AI, and the dictation AI when dictation is on
static func prepareAtStart(contextFile: Bool) -> String
static func reminders(everyone: Bool) -> String
static func webhook(transcript: Bool) -> String
static func summaryModel(_ ai: AIInUse) -> String
static func covers(engine: CoverEngine, summaryAI: AIInUse) -> String
static func coverRating(summaryAI: AIInUse) -> String
static func calendarCard(summaryAI: AIInUse) -> String

// Messages
static func filesIn(folder: String) -> String            // "No account needed. Your files are in \(folder)."
static func welcomeDone(folder: String) -> String        // "Kleoth is in the menu bar. Meetings are saved in \(folder)."
static func settingsUnreadable(reason: String) -> String // "\(reason) Click Allow Access, then Always Allow."
static let settingsUnreadableNow = "Recording works. Dictation and automatic steps wait."
static let settingsBroken = "Kleoth can't decode its settings and leaves them alone. To start over, delete \"dev.kleoth\" in Keychain Access and reopen Kleoth."
static let changeNotSaved = "Used until Kleoth quits. Try Again saves it."
static func meetingElsewhere(name: String, folder: String, reason: String) -> String  // "\(name) was saved in \(folder). \(reason)"
static let removeTranscript = "Remove the transcript and summary? The audio stays."
static func removeTranscripts(_ count: Int) -> String    // 1: the line above; else "Remove the transcripts and summaries of \(count) meetings? The audio stays."
static let removeGoesToTrash = "Every saved version goes to the Trash, also one from the Cloud."
static let noAI = "No summary. No AI is set up."
static let waiting = "Waiting for its turn."
static let cloudKeyMissing = "Add an ElevenLabs key in Settings first."
```

- `SetupOverview.Facts.init` gets `autoTranscribe: Bool` after `onDeviceModelDownloaded`.

- [ ] **Step 1: Write the tests** in `SettingsTextTests.swift`

```swift
@Suite struct SettingsTextTests {
    static let summaryAIs: [AIInUse] = [.unnamed, .notSetUp, .named(.openRouter), .named(.localServer), .named(.claudeCode), .named(.codex)]
    func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Every text with its limit. A text missing here is a text without a test.
    static var captions: [String] {
        [SettingsText.dictationShortcut, SettingsText.shortDictations, SettingsText.accessibility, SettingsText.shortcutSilent,
         SettingsText.fnKey, SettingsText.keptSound, SettingsText.shortcutTaken, SettingsText.agentMachine,
         SettingsText.agentMachineShared, SettingsText.worksOffline, SettingsText.waiting, SettingsText.cloudKeyMissing,
         SettingsText.webhookAddress, SettingsText.webhookSecret, SettingsText.promptTurnOn, SettingsText.noteFolder,
         SettingsText.commandFile, SettingsText.onDeviceModel, SettingsText.language, SettingsText.coversOff,
         SettingsText.randomLook, SettingsText.peopleFiles, SettingsText.previewEmpty, SettingsText.previewSample,
         SettingsText.keys, SettingsText.usage, SettingsText.usageWithoutKey, SettingsText.outputFolder,
         SettingsText.microphone, SettingsText.updates, SettingsText.screenRecording, SettingsText.screenRecordingNotAllowed,
         SettingsText.temporaryCopy, SettingsText.noTool, SettingsText.askInNewSession, SettingsText.pasteJSON,
         SettingsText.noMeetings]
            + CoverEngine.allCases.map(SettingsText.coverEngine)
    }
    @Test func captionsHaveAtMostFourteenWords() {
        for text in Self.captions { #expect(words(text) <= 14, "\(text)") }
    }
    @Test func textsThatSendHaveAtMostThirtyWords() {
        for (text, _) in Self.sending { #expect(words(text) <= 30, "\(text)") }
    }

    /// Each sending text with exactly the receivers it must name.
    static let receivers = ["ElevenLabs", "OpenRouter", "Claude Code", "Codex", "local server", "Apple's on-device AI", "your AI", "your agent", "your URL", "iCloud"]
    static let sending: [(String, Set<String>)] = Self.everyCombination()   // every row of the table below
    @Test func everyReceiverIsNamedAndNoOther() {
        for (text, expected) in Self.sending {
            #expect(Set(Self.receivers.filter { text.localizedCaseInsensitiveContains($0) }) == expected, "\(text)")
        }
    }
    @Test func whichAIIsInUse() {
        let codex = ProviderFactory.Selection(provider: .codex, model: "m", fellThroughFrom: nil)
        #expect(AIInUse(nil, pick: nil, for: .summary) == .unnamed)
        #expect(AIInUse(nil, pick: .codex, for: .dictation) == .unnamed)
        #expect(AIInUse(.success(codex), pick: .appleOnDevice, for: .summary) == .named(.codex))
        #expect(AIInUse(.failure(.noProvider), pick: nil, for: .summary) == .notSetUp)
        #expect(AIInUse(.failure(.noProvider), pick: .openRouter, for: .summary) == .named(.openRouter))   // no key yet
        #expect(AIInUse(.failure(.noProvider), pick: .appleOnDevice, for: .summary) == .notSetUp)          // can't summarize
        #expect(AIInUse(.failure(.noProvider), pick: .codex, for: .dictation) == .notSetUp)                // can't do dictation
        #expect(AIInUse(.failure(.backend("no models")), pick: .appleOnDevice, for: .summary) == .unnamed)
        #expect(AIInUse(.failure(.timedOut), pick: nil, for: .summary) == .unnamed)
        #expect(AIInUse(.failure(.timedOut), pick: .localServer, for: .summary) == .named(.localServer))
    }
}
```

  `everyCombination()` returns the text and the receivers for every row, and every AI and engine named in it:

  | Call | Text | Receivers |
  |---|---|---|
  | `backgroundTranscription` | as above | ElevenLabs |
  | `welcome` | as above. True for an AI on this Mac too: the transcript goes to it, and the line does not say it leaves. | your AI |
  | `tryAgainCloud` | as above | ElevenLabs |
  | `namesAndSpellings` with `[]`, each single AI of `summaryAIs`, and the pairs OpenRouter + Apple, Claude Code + OpenRouter, Codex + Codex, not set up + Apple | "One per line. The first 100 go to ElevenLabs, which costs slightly more" + "." / ", and to your AI." / ", and to X." / ", to X and to Y."; the same AI twice counts once, one that is not set up is left out | ElevenLabs and each AI given |
  | `prepareAtStart` true / false | "Sends the title, people, event notes and context file to your agent. Makes a thread for every meeting." / "Sends the title, people and event notes to your agent. …" | your agent |
  | `reminders` false / true | "Adds your tasks and those without an owner, each with the meeting's title, date and link. The list may sync with iCloud." / "Adds everyone's tasks, each with …" (the rest is the same) | iCloud |
  | `webhook` false / true | "Sends the title, date, people, summary and tasks to your URL." / "Sends the title, date, people, summary, tasks and full transcript to your URL." | your URL |
  | `summaryModel` for each of `summaryAIs` | "The transcript goes to X. Choose the AI in Accounts."; OpenRouter adds "Only models your account's data rules allow." Not set up: "No AI is set up. Choose one in Accounts." | X, or none |
  | `covers` for each engine × each of `summaryAIs` | "X gets the title, summary, tasks, nearby covers and your comments. Y gets the scene, with product and company names. Only participants' names are taken out." When X is Y: "X gets the title, summary, tasks, nearby covers and your comments, and the scene, with product and company names. Only participants' names are taken out." Not set up: "No AI is set up, so no cover can be drawn." | X and Y, or none |
  | `coverRating` for each of `summaryAIs` | "Stars choose the looks. Your words go to X with the next covers." Not set up: "Stars choose the looks. Your words stay on this Mac until an AI is set up." | X, or none |
  | `calendarCard` for each of `summaryAIs` | "Names meetings from your calendar. The title and people's names go to X for each summary." Not set up: "Names meetings from your calendar. With an AI set up, the title and people's names go to it for each summary." | X, or none |

  Also `messagesHaveAtMostThirtyWords`: `settingsBroken`, `settingsUnreadableNow`, `changeNotSaved`, `removeTranscript`,
  `removeTranscripts(3)`, `removeGoesToTrash`, `noAI`, `filesIn(folder: "~/Kleoth")`, `welcomeDone(folder: "~/Kleoth")`.

- [ ] **Step 2: Change the Overview tests.** `aFreshInstallReadsAsItIs` now expects, with `modelDownloaded: false`:
  `state == .needs("Not downloaded yet")` and `detail == nil`. Add:

```swift
@Test func transcriptionSaysWhetherItRunsByItself() throws {
    let on = try row(SetupOverview.rows(facts(modelDownloaded: true, autoTranscribe: true)), .transcription)
    #expect(on.state == .ready)
    #expect(on.description == "Turns each meeting you record into text, on this Mac.")
    let off = try row(SetupOverview.rows(facts(modelDownloaded: true, autoTranscribe: false)), .transcription)
    #expect(off.description == "Turns a meeting into text on this Mac, when you ask.")
}
@Test func rowsSayTasks() {
    for row in SetupOverview.rows(facts()) { #expect(!row.description.localizedCaseInsensitiveContains("action item")) }
}
```

  `AfterMeetingRemindersTests.swift:121` expects `.done("No tasks for you")`; for everyone it is `"No tasks"`.

- [ ] **Step 3: Run and see them fail**

Run: `swift test --filter "SettingsTextTests|SetupOverviewTests|AfterMeetingRemindersTests"`
Expected: does not compile, "cannot find 'SettingsText' in scope".

- [ ] **Step 4: Implement.** Texts exactly as given. Other strings that change: `SetupOverview.swift:93` "Writes each
  meeting's TL;DR, overview and tasks.", `:110` "Adds your tasks to Reminders.", `AIAppConnector.swift:144` "Which tasks
  from yesterday's meetings are mine?". `SettingsOverviewSection` passes `controller.settings.autoTranscribe`.

- [ ] **Step 5: Run everything**

Run: `swift build && swift test && rm -f app/.build/arm64-apple-macosx/debug/description.json && swift build --package-path app`
Expected: all pass, the app builds.

- [ ] **Step 6: Commit** `git commit -m "Core: short texts that name who gets what"`

---

### Task 3: The two pill changes

**Files:**
- Create: `Sources/KleothCore/Dictation/PillBars.swift`
- Modify: `app/Sources/KleothPillUI/DictationPillView.swift:673`, `:1277-1340`
- Modify: `app/Sources/KleothApp/Dictation/DictationController.swift:1009`, `:1758`, `:1776` and the comments that quote
  them (`:128`, `:745`, `:1538`, `:1747`, `:1788`), `app/Sources/KleothApp/Meetings/MeetingPillBridge.swift:247`,
  `app/Sources/KleothPillUI/PillTypes.swift:183` (comment), `app/Sources/pillsandbox/main.swift:250`,
  `app/Sources/dictate/main.swift:255`
- Test: `Tests/KleothCoreTests/PillBarsTests.swift`

**Interfaces:**
- Produces:

```swift
/// Heights of the listening bars, 0…1 of the free height. `time` nil = Reduce Motion: the bars follow the voice and
/// nothing moves by itself.
public enum PillBars {
    public static func weight(_ index: Int, of count: Int) -> Double
    public static func listening(_ index: Int, of count: Int, level: Double, time: TimeInterval?) -> Double
}
```

- [ ] **Step 1: Write the tests**

```swift
@Suite struct PillBarsTests {
    let count = 14
    @Test func withReduceMotionTheBarsFollowTheVoice() {
        for index in 0..<count {
            let quiet = PillBars.listening(index, of: count, level: 0, time: nil)
            let loud = PillBars.listening(index, of: count, level: 1, time: nil)
            #expect(quiet < 0.2)          // today silence stands at up to 0.45
            #expect(loud > quiet + 0.2)
        }
        #expect(PillBars.listening(7, of: count, level: 0.3, time: nil) < PillBars.listening(7, of: count, level: 0.6, time: nil))
    }
    @Test func aBadLevelIsSilence() {
        for level in [Double.nan, .infinity, -1] {
            #expect(PillBars.listening(3, of: count, level: level, time: nil) == PillBars.listening(3, of: count, level: 0, time: nil))
        }
        #expect(PillBars.listening(3, of: count, level: 9, time: nil) <= 1)
    }
    @Test func fullMotionIsWhatItWas() {
        // The formula of DictationPillView.swift:1323-1328 at 0.9.0, written out.
        for (index, level, time) in [(0, 0.0, 0.0), (6, 0.5, 1.7), (13, 1.0, 42.25)] {
            let x = (Double(index) - 6.5) / 7
            let weight = 0.35 + 0.65 * exp(-2.2 * x * x)
            let drift = 0.5 + 0.5 * sin(time * 2.1 + Double(index) * 0.8) * sin(time * 0.9 + Double(index) * 0.35)
            let floor = 0.06 + 0.10 * drift
            let expected = floor + (1 - floor) * level * weight * (0.8 + 0.2 * drift)
            #expect(abs(PillBars.listening(index, of: 14, level: level, time: time) - expected) < 1e-9)
        }
    }
}
```

- [ ] **Step 2: Run and see it fail.** Run: `swift test --filter PillBarsTests`. Expected: "cannot find 'PillBars' in scope".
- [ ] **Step 3: Implement.** Without a time the drift is 0.5. `Waveform` uses `PillBars` for `.live` and passes nil under
  Reduce Motion. The working wave under Reduce Motion stays still, and nothing else in the view changes.
- [ ] **Step 4: Change the words**

  | Where | New |
  |---|---|
  | `DictationController.swift:1758` | `"\(summary.cause) — saved in Kleoth"` |
  | `:1776` | `"Stopped — saved in Kleoth"` |
  | `:1009` | `"Nothing was heard — the audio is still in Kleoth"` |
  | `MeetingPillBridge.swift:247` | `"The meeting stopped with an error — its audio is in Kleoth"` |
  | `DictationPillView.swift:673` | `Button("Open in Kleoth")` |
  | sandbox `:250`, `dictate` `:255` | the same words as the app |

  "Dictation history…" in the pill's menu stays until the window is renamed (stage 6).

Run: `grep -rnE '"[^"]*(saved to|is still in|is in|Open in) History' app/Sources --include='*.swift'`
Expected: no output.

- [ ] **Step 5: Films.** Run: `swift test && swift build --package-path app && bash app/pill-film-check.sh <dir>`.
  Expected: 25 films, all `ok`. Then one more for the eye:
  `app/.build/debug/pillsandbox --film <dir>/rm --motion off --edge bottom --sequence idle@1,listening@3,done@1`.
  Look at the frames of "listening": the bars have different heights in different frames.
- [ ] **Step 6: Commit** `git commit -m "Pill: bars follow the voice with Reduce Motion, saved in Kleoth"`

---

### Task 4: Speaker names, colours, contrast, times

**Files:**
- Create: `Sources/KleothCore/SpeakerMapping/SpeakerDisplay.swift`, `Sources/KleothCore/Rendering/ClockTime.swift`,
  `Sources/KleothCore/Rendering/StatusShade.swift`
- Modify: `app/Sources/KleothApp/Views/KleothTheme.swift:51-118`, `:195-280`; `Views/MeetingSummaryView.swift:51`,
  `:60-84`, `:131-180`, `:206-212`; `Views/SpeakerRenameView.swift:65-80`; `Views/HistoryFullTextSearch.swift:98-140`;
  `Views/MeetingAudioPlayer.swift:62-70`; `Views/RecordingTranscriptView.swift:163-167`
- Test: `Tests/KleothCoreTests/SpeakerDisplayTests.swift`, `ClockTimeTests.swift`, `StatusShadeTests.swift`

**Interfaces:**
- Produces:

```swift
public enum SpeakerDisplay {
    public enum Slot: Sendable, Equatable { case you, them, other(Int) }
    public static func name(id: String, name: String?) -> String
    public static func id(named name: String, in transcript: Transcript?) -> String?
    public static func slot(id: String, name: String?) -> Slot      // the same in every launch
}
public enum ClockTime { public static func text(_ seconds: Double) -> String }   // "4:05", "1:02:05"
public struct StatusShade: Sendable, Equatable {
    public var red, green, blue: Double                             // sRGB, 0…1
    public static let failureLight, failureDark, pendingLight, pendingDark: StatusShade
    public func contrast(with other: StatusShade) -> Double         // WCAG 2 ratio
}
// app
extension KleothPalette { static let failureText: Color; static let pendingText: Color }
struct KleothStatusLabel: View { init(_ text: String, systemImage: String, tone: Tone) ; enum Tone { case success, pending, failure } }
```

- [ ] **Step 1: Write the tests**

```swift
@Test func aSpeakerWithoutANameHasANumber() {
    #expect(SpeakerDisplay.name(id: "speaker_2", name: nil) == "Speaker 3")
    #expect(SpeakerDisplay.name(id: "speaker_2", name: "  ") == "Speaker 3")
    #expect(SpeakerDisplay.name(id: "speaker_2", name: "speaker_2") == "Speaker 3")
    #expect(SpeakerDisplay.name(id: "speaker_0", name: "Wren") == "Wren")
    #expect(SpeakerDisplay.name(id: "guest", name: nil) == "guest")
}
@Test func aHighlightTakesItsSpeakersId() {
    let transcript = Transcript(utterances: [Utterance(speakerId: "speaker_0", speakerName: "Wren", text: "Hello"),
                                             Utterance(speakerId: "speaker_2", text: "Hi")], languageCode: "en", durationSecs: 2)
    #expect(SpeakerDisplay.id(named: " wren ", in: transcript) == "speaker_0")
    #expect(SpeakerDisplay.id(named: "speaker_2", in: transcript) == "speaker_2")
    #expect(SpeakerDisplay.id(named: "Ines", in: transcript) == nil)
}
@Test func slotsNeverDependOnTheLaunch() {
    #expect(SpeakerDisplay.slot(id: "speaker_0", name: "Wren") == .you)
    #expect(SpeakerDisplay.slot(id: "speaker_1", name: nil) == .them)
    #expect(SpeakerDisplay.slot(id: "x", name: "You") == .you)
    #expect(SpeakerDisplay.slot(id: "speaker_2", name: nil) == .other(2))
    #expect(SpeakerDisplay.slot(id: "Ines", name: "Ines") == .other(0xc16))   // pinned: FNV-1a of "ines"
}
@Test func timesHaveOneFormat() {
    #expect([0, 65, 599.9, 3725, 36_000].map(ClockTime.text) == ["0:00", "1:05", "9:59", "1:02:05", "10:00:00"])
    #expect(ClockTime.text(-3) == "0:00" && ClockTime.text(.nan) == "0:00")
}
@Test func statusWordsReachFourAndAHalf() {
    func grey(_ v: Double) -> StatusShade { StatusShade(red: v / 255, green: v / 255, blue: v / 255) }
    for background in [255.0, 246, 236].map(grey) {
        #expect(StatusShade.failureLight.contrast(with: background) >= 4.5)
        #expect(StatusShade.pendingLight.contrast(with: background) >= 4.5)
    }
    for background in [30.0, 40, 50].map(grey) {
        #expect(StatusShade.failureDark.contrast(with: background) >= 4.5)
        #expect(StatusShade.pendingDark.contrast(with: background) >= 4.5)
    }
    #expect(abs(grey(0).contrast(with: grey(255)) - 21) < 0.01)
}
```

- [ ] **Step 2: Run and see them fail.** Run: `swift test --filter "SpeakerDisplay|ClockTime|StatusShade"`. Expected: does
  not compile.
- [ ] **Step 3: Implement.** Shades: failure `#9F1D17` light, `#FF7A73` dark; pending `#7F3F00` light, `#FF9F0A` dark. An
  id without a number at its end gives `.other(Int(hash & 0xFFF))`, where `hash` is 32-bit FNV-1a of the lower-cased,
  trimmed id in UTF-8.
- [ ] **Step 4: Use them in the views**
  - `KleothPalette.speakerColor` maps the slot: you, them, or `extraSpeakerTints[n % count]`. No `hashValue` is left.
  - `KleothPill` and `KleothTierBadge`: words in `.primary`, colour only in the symbol and the wash; the selected-row
    look (`backgroundProminence`) stays. The badge goes from `.caption2.bold()` to `.subheadline.weight(.medium)` (11 pt).
  - `KleothStatusLabel`: symbol in the tint; words `.primary` for success, `failureText` or `pendingText` for the others.
    Those two are dynamic `NSColor`s with the four shades.
  - `MeetingSummaryView`: the header "Action Items" becomes "Tasks". Highlights use the id from `SpeakerDisplay.id`, else
    the name. The speaker's name is `.primary`, the dot has the colour. Owners, highlight and transcript names go through
    `SpeakerDisplay.name`. Times use `ClockTime`; a missing time stays `--`.
  - `SpeakerRenameView`: "Name for Speaker 3", the same dot. What it saves does not change.
  - `HistoryFullTextSearch`: "Task", the speaker through `SpeakerDisplay.name`, `MeetingSearchTime` deleted for
    `ClockTime`. `MeetingAudioPlayer.time` and `RecordingTranscriptView.timestamp` call `ClockTime`.
  - `MarkdownRenderer`, `TranscriptText`, the CLI, MCP and `ElapsedFormatter` stay as they are.

Run: `grep -rn "hashValue" app/Sources/KleothApp/Views/KleothTheme.swift; grep -rn '"Action Items"' app/Sources/KleothApp/Views`
Expected: no output.

- [ ] **Step 5: Build and test.** Run: `swift test && rm -f app/.build/arm64-apple-macosx/debug/description.json && swift build --package-path app`.
  Expected: all pass.
- [ ] **Step 6: Commit** `git commit -m "Speaker names, steady colours, readable status words, one time format"`

---

### Task 5: The app keeps failures and says what runs

After Task 1. **Files:** Modify `app/Sources/KleothApp/RecordingController.swift` only.

**Interfaces:**
- Consumes: Task 1; `SettingsText.cloudKeyMissing` only if Task 2 is merged, else the same words.
- Produces:

```swift
// RecentMeeting: public var status: MeetingStatus   (init parameter with default .init())
@Published private(set) var meetingWork: [String: MeetingWork]          // by standardized path
@Published public private(set) var startFailure: String?                // nil again when a start is tried
func condition(of meeting: RecentMeeting) -> MeetingCondition
func dismiss(_ note: MeetingNote, in dir: URL)
func retry(_ retry: MeetingRetry, _ meeting: RecentMeeting) async
func enqueuePipelineJob(for dir: URL? = nil, _ job: @escaping @MainActor @Sendable () async -> Void)
func showInDemo(work: [String: MeetingWork], startFailure: String?, providerStatus: ProviderStatus?)   // does nothing unless DemoMode.isOn
```

`isProcessingMeeting`, `isSummarizingMeeting`, `meetingError(for:)`, `clearMeetingError(for:)` stay until Task 6.

- [ ] **Step 1: What runs and what waits.** `meetingWork[path]` is set where the folder is marked:

  | Where | Work |
  |---|---|
  | `stop()` `:1404`; `finishLeftoverBeforeTranscribing` `:3389` | `.saving` |
  | `fullyTranscribe` `:2325`, `transcribeOnDevice` `:2538`, `transcribeSaved` `:2746`, `transcribeExistingFile` `:1833`; `stop()` when it hands over (`:1574`) | `.waiting` |
  | `enqueuePipelineJob(for:)`, when the job starts | `.transcribing` |
  | the pipeline's `onPhase` | `.transcribing`, `.summarizing` |
  | `summarize(_:)` `:949` | `.summarizing` |
  | `unmarkProcessing` | removed |

  The mark at the start of `runPipeline` (`:2170`) must not put a running job back to waiting. `onPhase` hops to the main
  actor; it changes nothing once the folder is no longer in `processingPaths`. Jobs for covers and screen recordings pass
  no folder. `isSummarizingMeeting` reads `meetingWork == .summarizing`; `summarizingPaths` goes.

- [ ] **Step 2: One way to say a problem.** Add `private func report(_ problem: MeetingProblem, in dir: URL?, busy: Bool = false)`.
  It carries out `problem.outcome(busy:)`:
  - `.keep`: `statusMessage = "\(step.title): \(message)"`, then `recordFailure`, then `refreshStatus(dir)`. In demo mode, or
    when the write throws, "\(step.title): \(message)" goes in `meetingErrors`. It also takes the folder out of
    `hiddenFailures` (Step 4).
  - `.thisLaunch`: status line and `meetingErrors`. `.statusLine`: status line only. `dir == nil` is always status line only.
  - `log.error` names the folder and the step, never the message.

  `refreshStatus(dir)` reads `status.json` again and puts it in that row of `recentMeetings`.
  `reportMeetingError`, `reportSummaryFailure` and `reportSummarizerUnavailable` go. `makeSummarizer()` can throw any error,
  so `reason` is `error as? ProviderError ?? .backend(error.localizedDescription)`. The calls become:

  | RC | Problem |
  |---|---|
  | `:937` | `.noSummaryAI(reason, picked:, asked: true)`, `busy: isProcessingMeeting(dir)` |
  | `:1001`, `:2286`, `:2492`, `:2676` | `.summaryFailed` |
  | `:1464` | `.stopFailed` |
  | `:2229`, `:2408`, `:2639` | `.noSummaryAI(reason, picked:, asked: false)`, kept in a variable and reported after `pipeline.run` returned: saving the transcript removes any failure |
  | `:2300` | `.transcriptionFailed(reason, .onDevice, restored: false)`; `nil` as folder when it holds no audio, as after a failed import (`:1831`) |
  | `:2427`, `:2597` | `.transcriptNotPutAway(reason, .cloud)`, `.onDevice` |
  | `:2516`, `:2699` | `.transcriptionFailed(reason, .cloud, restored:)`, `.onDevice` |
  | `:2316` no ElevenLabs key | `.passing("Add an ElevenLabs key in Settings first.")` on the meeting; today only the status line has it, and Try Again would seem dead |
  | `:675`, `:1496`, `:2722`, `:3257`, `:3382`, `:3398`, `:3404`, `:3409`, `:3416`, `:3446`, `:3450`, `:3454` | `.passing` with the words of today |

- [ ] **Step 3: Nothing on disk changes when a job starts.** `markProcessing` clears `meetingErrors` as today and leaves
  `status.json` alone. Success removes the failure inside `save`. After a run, a summary and a rename: `refreshStatus(dir)`,
  or the list reload that is there already. `rename(meetingDir:map:)` `:1882` passes `summaryIsNew: false`.

  After a pass over an unfinished folder, in `recoverUnfinishedMeeting` (`:3244-3262`) and in
  `finishLeftoverBeforeTranscribing` (`:3406-3418`), `SoundFinish(finishedLane:lanesLeft:hasTranscript:)` decides:
  `.stillUnfinished` as today; `.transcriptLacksIt` always reports `.soundFinishedAfterTranscript`, which replaces an
  earlier failure; `.clearAudioFailure` calls `clearFailure([.audio])`; `.nothing` does nothing.

- [ ] **Step 4: The lost microphone, and dismissing**
  - Normal stop, `:1446` and `:1477-1483`. One failed buffer sets `micWriteFailed` (`MicCapture.swift:148-152`), so it
    proves no loss of the whole. In the detached task, when the microphone is not unfinished:
    - `microphoneLost(in: dir)` is true: status line and log as today, and after `writeMetadata`
      `recordMissingMicrophone(in: dir)`.
    - It is false, but `micWriteFailed` is set or `mic.m4a` holds no sound: status line, and the folder goes in a set
      `microphonePartlyLost` (this launch only). `condition(of:)` passes "Some of your microphone's sound may be missing."
      as `damagedLanes` when `laneNotes` has none. Not `.passing`: transcription starts right after and `markProcessing`
      clears `meetingErrors` (`:2141`, `:2170`).
  - Quit: nothing here. The marker stays (`:1720`), and the next launch finds an empty microphone.
  - Launch pass `:3249` and `finishLeftoverBeforeTranscribing` `:3412`: when `UnfinishedMeetingRecovery.microphoneLost(in:)`
    (off the main actor).
  - When a write throws: a set `microphoneLostInMemory`, which `condition(of:)` adds. `loadRecentMeetings` replaces only
    `laneNotes` (`:2905`), so both sets survive. Demo mode records nothing.
  - `dismiss`: `.failure` calls `dismissFailure(at: Date(), in:)`, then `refreshStatus(dir)`. In demo mode it writes
    nothing. In demo mode, or when the write throws, the folder goes in a set `hiddenFailures` (this launch only), which is
    `hidesFailure`. `.message` removes the memory entry. `.missingMicrophone` and `.damagedLane` add the path to
    `dismissedLaneNotes`, for this launch.
  - `rekeyMeetingNotes` (`:642`) moves the new sets with the folder, as it does the old ones.

- [ ] **Step 5: Facts and Try Again.** `loadRecentMeetings` fills `status` in both branches (`:2857`, `:2891`), also in demo
  mode, where it only reads. `condition(of:)` passes `meetingErrors`, the damaged-lane note, the four sets and
  `activeRecordingDir`. `retry(_:_:)`: `.summarize` calls `summarize`; `.transcribeInCloud` calls `fullyTranscribe`;
  `.transcribeOnDevice` calls `transcribeSaved` without a transcript and `transcribeOnDevice` with one. All of them check
  the settings and a running job themselves.

- [ ] **Step 6: A start that fails says why.** In `start()` (`:1307`): `startFailure = nil` after the `isRecording` guard;
  at `:1320` and `:1363` it gets the same text as `statusMessage`. A refusal for consent sets none, since its window
  opens. `handle(_:)` (`:850`) needs no change: the value is published. `statusMessage` stays for
  `KleothIntents.swift:31` and `ConsentView.swift:165`.

- [ ] **Step 7: Check by reading and by build**

Run: `rm -f app/.build/arm64-apple-macosx/debug/description.json; swift build --package-path app && swift test --package-path app && swift test`
Expected: all pass.
Run: `grep -nE "meetingErrors\[|recordFailure\(|recordMissingMicrophone\(" app/Sources/KleothApp/RecordingController.swift`
Expected: `recordFailure(` only in `report`; `meetingErrors[` only in `report`, `dismiss`, `markProcessing`, `rekeyMeetingNotes`,
`condition(of:)` and the two old getters; three calls that record the microphone, all behind the demo check.

- [ ] **Step 8: Commit** `git commit -m "App: failures and a lost microphone survive a restart"`

---

### Task 6: The list, the page and the popover say it

After Tasks 2, 4 and 5. **Files:**
- Create: `app/Sources/KleothApp/Views/MeetingStateLabel.swift`
- Modify: `Views/HistoryView.swift:22-33`, `:183-296`, `:298`, `:500-615`; `Views/MeetingDetailView.swift:101-114`,
  `:149-171`, `:267-278`, `:302-315`, `:362-470`, `:567-572`; `Views/MenuView.swift:114-122`, `:276-306`, `:424-452`,
  `:556-575`, `:718-803`; `Views/RecordingsListView.swift:93-110`, `:206`; `Views/RecordingDetailView.swift:133`, `:149`;
  `Views/DictationsListView.swift:111`;
  `AfterMeeting/AfterMeetingActionsView.swift:135` (path under `app/Sources/KleothApp/`)
- Modify: `RecordingController.swift` (delete the four old functions once nothing calls them)

**Interfaces:**
- Consumes: `controller.condition(of:)`, `dismiss`, `retry`, `startFailure`, `meetingWork`; `AIInUse`; `SettingsText.noAI`,
  `removeTranscripts`, `removeGoesToTrash`, `waiting`, `tryAgainCloud`, `noMeetings`, `calendarCard`; `KleothStatusLabel`,
  `KleothPalette.failureText`.
- Produces: `struct MeetingStateLabel: View { init(_ condition: MeetingCondition) }`;
  `struct CalendarSuggestionCard: View { init(summaryAI: AIInUse, notNow: @escaping () -> Void, enable: @escaping () -> Void) }`,
  taken out of `MenuView.swift:114-139`;
  `struct HistorySidebarHeader: View { init(scope: Binding<HistoryScope>, startFailure: String?) }`;
  `MeetingSidebarRow` and `RecentMeetingRow` without `private`, both taking `condition: MeetingCondition` instead of `errorMessage` and
  `isSummarizing` (Task 8 draws them).

- [ ] **Step 1: `MeetingStateLabel`.** One line, 11 pt (`.subheadline`), cut at the end, the whole text as tooltip,
  nothing when `rowText` is nil. A small spinner for saving, transcribing and summarizing; `clock` for waiting;
  `exclamationmark.triangle.fill` in red for failed; the same in orange for a note; `waveform` and `doc.text` in grey for
  "Not transcribed" and "No summary". VoiceOver reads `spoken` as one element. In a selected row the words follow the
  row's white, as `KleothPill` does (`KleothTheme.swift:206`).
- [ ] **Step 2: The list.** `statusBadge` (`:585`): the state label, then the On-device or Cloud badge when nothing is
  running, then the after-meeting mark as now. The "Untranscribed" and "Failed" chips go. `HistoryScope.label`:
  "Screen recordings". Task 8 looks at it in a 260 pt sidebar and may shorten it. Empty list: title "No meetings yet.", the
  message about `kleoth transcribe` goes.
- [ ] **Step 3: Remove Transcription asks.** In the list and on the page: a `confirmationDialog` with
  `SettingsText.removeTranscripts(count)` as title, `removeGoesToTrash` as message (the saved versions go too,
  `MeetingStore.swift:383`), buttons "Remove" (destructive) and Cancel. The list has a dialog for
  covers on the same view (`:226`): attach the new one to another view in the tree, or one of the two never opens. Use
  `presenting:` as there. The page's toolbar label becomes "Remove Transcription…".
- [ ] **Step 4: The page**
  - `meetingErrorCard` (`:402`) becomes one card per note: title, detail, "Try Again" when `note.retry` is set
    (`controller.retry`), ✕ (`controller.dismiss(note, in:)`). For the Cloud, Try Again has the tooltip `tryAgainCloud`.
    Red for a failure and a message, orange for a lane. Lane notes also show while a job runs.
  - The banner (`:390`): `SettingsText.waiting` when waiting (the queue also runs screen recordings, dictations and
    covers), "Saving…", "Writing the summary…", else "Transcribing…". The upload text and bar show only while this meeting transcribes. It never repeats another meeting's
    status line.
  - The no-transcript view (`:446`): the same four texts while something runs; the sentence under them goes. Else "Not
    transcribed." as headline. The buttons keep their place and action.
  - The chip "No summary yet" becomes "No summary". When the state is `.noSummary` and
    `AIInUse(providerStatus?.summary, pick: controller.settings.effectiveProviderSettings.pick, for: .summary)` is
    `.notSetUp`: the line `SettingsText.noAI` with "Open Settings" replaces both
    the chip and the disabled Summarize button, so "No summary" is said once. The button opens
    Settings → Accounts through `SettingsRouting`. It is a plain line, not a card, and is not there while `providerStatus`
    is nil. With an AI picked, the button and its tooltip stay as today.
- [ ] **Step 5: The popover**
  - `RecentMeetingRow`: the state label in place of the chip and the spinner. The dot is orange for "Not transcribed", red
    for failed, else the accent.
  - Under the record button: `startFailure` in `failureText`, whole, with `exclamationmark.triangle.fill`. While it is
    there, `statusLine` does not repeat the same text.
  - No meetings: `SettingsText.noMeetings`. Calendar card: `CalendarSuggestionCard`.
- [ ] **Step 6: The History window** shows `startFailure` too: `HistorySidebarHeader` is the picker with one red line above
  it, only while there is one. It goes in stage 1's `.kleothSidebarHeader { … }` in all three lists (`HistoryView.swift:261`,
  `RecordingsListView.swift:110`, `DictationsListView.swift:111`) and sets no background of its own.
- [ ] **Step 7: Names.** `RecordingsListView`: title "Screen recordings", "Not transcribed", and in the empty state
  "Screen recordings land in your Kleoth folder and are transcribed on device." `RecordingDetailView`: "Screen recording
  title", "Click to rename this screen recording". `AfterMeetingActionsView.swift:135`: "Add the tasks not in Reminders
  yet." Readable status words (Task 4) at `AfterMeetingActionsView.swift:67`, `:98` and `MenuView.swift:471`:
  `failureText` and `pendingText` for the words, the old tint for the symbol.

Run: `grep -rnE '"[^"]*([Uu]ntranscribed|[Aa]ction [Ii]tem)|"Recordings"' app/Sources/KleothApp/Views/{HistoryView,MeetingDetailView,MenuView,RecordingsListView,RecordingDetailView}.swift app/Sources/KleothApp/AfterMeeting/AfterMeetingActionsView.swift | grep -v '//'`
Expected: no output.

- [ ] **Step 8: Build.** Run: `swift build --package-path app && swift test --package-path app`. Expected: pass, no new
  warning.
- [ ] **Step 9: Commit** `git commit -m "Meetings say their state; Remove Transcription asks first"`

---

### Task 7: The captions in the app

After Tasks 2 and 4. **Files:** Modify, all under `app/Sources/KleothApp/`: the files in the table of Step 1, and for Step 3
also `Views/SettingsOverviewSection.swift`, `Views/SettingsAIProviderSection.swift`, `Views/ConsentView.swift`,
`Views/DictationDetailView.swift`, `Views/RecordingTranscriptView.swift`. No other.

**Interfaces:**
- Consumes: `SettingsText`, `KleothStatusLabel`, `KleothPalette.failureText`, `pendingText`.
- The AIs: `AIInUse(controller.providerStatus?.summary, pick: controller.settings.effectiveProviderSettings.pick,
  for: .summary)` and the same for `.dictation`. For Names and spellings: the summary AI, and the dictation AI when dictation is on.
- Produces, for Task 8's pictures: `OnboardingView.init(startingAt: Step = .welcome)` with `Step` no longer private;
  `SettingsUnavailableContent(availability:isReading:retry:)` and `SettingsUnavailableCard(availability:isReading:retry:)`,
  the bodies of `SettingsUnavailableView` and `SettingsUnavailableNotice` with plain values.

- [ ] **Step 1: Replace the texts.** Names are members of `SettingsText`. Two names in one row are two
  strings, one under the other.

  | File | Line | New |
  |---|---|---|
  | `Views/SettingsDictationSection.swift` | 60 | `dictationShortcut` (tooltip) |
  | | 85 | `shortDictations` (tooltip, as today) |
  | | 150, 156 | `accessibility`, `shortcutSilent` |
  | | 179 | `fnKey` |
  | | 231 | the number of terms, then `namesAndSpellings` |
  | `LiveHelp/SettingsLiveCheckSection.swift` | 54 | `prepareAtStart(contextFile:)` |
  | | 58 | `backgroundTranscription` |
  | | 67 | `keptSound`; the label above it stays |
  | | 79 | `shortcutTaken` |
  | | 111 | `agentMachine` |
  | `AfterMeeting/SettingsAfterMeetingSection.swift` | 65 | `webhookAddress` |
  | | 79 | `agentMachineShared` |
  | | 183, 208 | "Add tasks to Reminders", "Everyone's tasks, not only yours" |
  | | 214 | `reminders(everyone:)` |
  | | 256 | `webhookSecret` |
  | | 264 | `webhook(transcript:)` |
  | | 462, 479 | `noteFolder`, `commandFile` |
  | | the sheet that turns Your prompt on (`AfterMeeting/PromptTurnOnSheet.swift`) | `promptTurnOn` |
  | `Views/SettingsView.swift` | 403 | "Open Screen Recordings" |
  | | 454 | `keys` |
  | | 479 | `outputFolder`, then count and size as now |
  | | 537 | `onDeviceModel`, `language` |
  | | 607 | `summaryModel` |
  | | 622, 680 | `usageWithoutKey`, `usage` |
  | | 855 | `microphone` |
  | | 869 | dropped, with its footer |
  | | 932 | `updates` |
  | `Views/SettingsCoversSection.swift` | 142 | Off: `coversOff`. On: `covers(engine:summaryAI:)`, `coverEngine`, and `randomLook` when the look is Random |
  | `Views/SettingsPersonalContextSection.swift` | 49 | `peopleFiles` |
  | | 174, 200 | `previewEmpty`, `previewSample` |
  | `Views/SettingsScreenRecordingSection.swift` | 45 | "Open Screen Recordings Folder" |
  | | 52, 71 | `screenRecording`, `screenRecordingNotAllowed` |
  | `Views/SettingsUnavailableView.swift` | 32, 74 | `settingsUnreadable(reason:)` |
  | | 45 | `settingsUnreadableNow` |
  | | 102, 118, 152 | `settingsBroken`, `meetingElsewhere`, `changeNotSaved` |
  | `Connect/SettingsAIAppsSection.swift` | 20, 24, 63 | `temporaryCopy`, `noTool`, `askInNewSession` |
  | | the JSON row (30 to 45) | `pasteJSON` |
  | `Views/CoverRatingRow.swift` | 67 | `coverRating(summaryAI:)` |
  | `Views/OnboardingView.swift` | 152, 162 | `welcome`, `worksOffline` |
  | | 164, 420 | `filesIn(folder:)`, `welcomeDone(folder:)`, with the folder in use |
  | | 336 | `onDeviceModel`. The line is fixed and also shows when the model is there; the card under it says how far the download is |
  | | 354 | `language` |

- [ ] **Step 2: In the texts that wait for stage 3, only the name changes:** "action items" to "tasks" in
  `SettingsPersonalContextSection.swift:86`, `SettingsAfterMeetingSection.swift:175`, `SettingsAIAppsSection.swift:46`.
  Every other word there stays.
- [ ] **Step 3: Readable status words.** `Label`s and `Text`s that colour their words with `successTint`, `pendingTint` or
  `failureTint` use `KleothStatusLabel`, or `failureText` where there is no symbol: `SettingsOverviewSection.swift:62-69`,
  `SettingsLiveCheckSection.swift:80-126`, `SettingsAIAppsSection.swift:96`, `SettingsCoversSection.swift:78`,
  `SettingsAIProviderSection.swift:69`, `SettingsDictationSection.swift:143`, `SettingsScreenRecordingSection.swift:64`,
  `SettingsView.swift:654`, `SettingsAfterMeetingSection.swift:164`, `:189`, `:236`, `:343`, `:382`, `:390`, `:402`,
  `CoverRatingRow.swift:82`, `ConsentView.swift:129`, `OnboardingView.swift:392`, `:603`, `DictationDetailView.swift:278`,
  `RecordingTranscriptView.swift:271`. A symbol alone keeps its tint.
  `RecordingTranscriptView.swift:308` ("nothing leaves this Mac") is about the on-device engine, so it is true and stays.
- [ ] **Step 4: Tick off §3.3 by hand.** Go through both tables of the spec. For each row write in the commit message:
  done here, or stage 3. No row may be missing.

Run: `git diff --name-only $(git merge-base feature/redesign-2-words HEAD) | grep '\.swift$' | xargs grep -nE '"[^"]*(nothing leaves your|[Aa]ction items?|[Uu]ntranscribed)' | grep -v '//'`
Expected: no output. Task 9 looks through the whole app; Task 6 may still be at work here.

- [ ] **Step 5: Build and test.** Run: `swift build --package-path app && swift test`. Expected: pass.
- [ ] **Step 6: Commit** `git commit -m "Settings and welcome texts: short, true, naming who gets what"`

---

### Task 8: The `pages` script

After Tasks 6 and 7. **Files:**
- Create: `app/branding-src/demo/make-pages-data.ts`
- Modify: `app/Sources/KleothApp/DemoDirector.swift:23-42` (scripts), `:83` (message), `:129` (`windowSize`), `:145` (`begin`),
  `:271-286` (meeting script), `:370` (share `still`), `:567`; `app/branding-src/demo/make-app-demos.sh:6-8`, `:86` (`film`)
- Modify, only if the picture says so: `app/Sources/KleothApp/Views/HistoryView.swift:30`

**Interfaces:**
- Consumes: `showInDemo(work:startFailure:providerStatus:)`, `MeetingSidebarRow`, `RecentMeetingRow`, `HistorySidebarHeader`,
  `CalendarSuggestionCard`, `OnboardingView(startingAt:)`, `SettingsUnavailableContent`, `SettingsUnavailableCard`.
- Produces: `Script.pages`; `KLEOTH_DEMO_SCRIPT=pages KLEOTH_DEMO_FRAMES=<dir> bash app/branding-src/demo/make-app-demos.sh <data>`.

- [ ] **Step 1: The invented meetings.** `bun app/branding-src/demo/make-pages-data.ts <new folder>` writes, with
  `.kleoth-demo` and the refusals of `make-demo-data.ts` (never the real `~/Kleoth`, never a folder it did not make):

  | Folder | Holds |
  |---|---|
  | `meeting-2026-01-05-100000` | cover (`docs/assets/social-preview.png` as 1536×864 `cover.png`), summary, 3 tasks, two named speakers and an unnamed `speaker_2` |
  | `…-01-06-100000` | the same without a cover |
  | `…-01-07-100000` | short: 40 seconds, one-line summary, no tasks |
  | `…-01-08-100000` | not transcribed |
  | `…-01-09-100000` | transcription failed, no transcript |
  | `…-01-10-100000` | transcript, summary failed |
  | `…-01-11-100000` | all there, a failed Cloud run |
  | `…-01-12-100000` | all there, `missing_lanes: ["mic"]` |
  | `…-01-13-100000` | transcript, no summary |
  | `…-01-14-100000` | long: 70 minutes, 200 turns, a Russian title of 90 characters, 12 tasks |

  Each has `meeting.m4a` of its length made by ffmpeg (a quiet tone). Failures are dated after the folder's files. People
  are Wren, Ines and Tomas; the company is Northwind Lighthouses. No network, no AI.

- [ ] **Step 2: The script.** Move `still` out of `ratingScript` so both use it. `pages` never orders a window in. For
  light and dark it writes one picture, captioned "light · *name*", of: each meeting's page (660×900); a page waiting,
  transcribing and writing the summary, set by `showInDemo`; the no-summary page with every AI unavailable; all ten rows
  under each other (300 pt wide); the same rows with one waiting, one transcribing; the popover with `startFailure`
  "Could not start recording: the microphone is in use."; each Settings page (780 wide, 1400 high, so its captions are
  all in the picture); the sidebar header 260 pt wide, without and with a failed start; the calendar card for an AI, for one
  still looked up and for none; the five welcome steps; the unreadable-settings page and card, for a denied item and for
  a broken one; the sheet that turns Your prompt on. The 150 s limit in `begin` grows to 300 s for this script.

  `open -W` hides the app's exit status. So for an empty picture, a missing meeting or the time limit the script writes
  "pages failed: …" with `report`, and `film()` ends with
  `if grep -q '^demo: .* failed: ' "$2/director.log"; then exit 1; fi`.
- [ ] **Step 3: The film finds "Tasks".** `meetingScript`: "Action Items" becomes "Tasks" in `:275` and `:280`, the caption
  "Tasks, with who owns them". `measureSections` (`:567`) uses `contains`, and "tasks" can be a word in the summary. A
  line is the header only when it is the title, or the title after at most two characters and a space (the symbol, read
  as text). "Per-Speaker Highlights" stays.
- [ ] **Step 4: Run it**

```bash
D=$(mktemp -d); bun app/branding-src/demo/make-pages-data.ts "$D/data"
KLEOTH_DEMO_SCRIPT=pages KLEOTH_DEMO_FRAMES="$D/pages" bash app/branding-src/demo/make-app-demos.sh "$D/data"
KLEOTH_DEMO_SCRIPT=meeting KLEOTH_DEMO_FRAMES="$D/meeting" bash app/branding-src/demo/make-app-demos.sh "$D/data"
KLEOTH_DEMO_SCRIPT=rating KLEOTH_DEMO_FRAMES="$D/rating" bash app/branding-src/demo/make-app-demos.sh "$D/data"
grep -c . "$D/pages/frames.txt"; cat "$D"/*/director.log
```

Expected: every command exits 0; pictures for every state in both looks; no "did not find the Tasks header". The data
folder is unchanged afterwards: `shasum` of every `status.json` is the same before and after (demo mode never writes).

- [ ] **Step 5: Look at every picture.** For each: the state's words are right, nothing is cut that must be read, words
  can be read in light and dark, "Speaker 3" and not `speaker_2`, the same speaker has the same colour in highlights and
  transcript. List what is wrong and fix it in the view it belongs to.

  The picker: "Screen recordings" is the approved name. If the picture at 260 pt shows all three names whole, it stays. If
  one is cut, the segment becomes "Screen" with `.accessibilityLabel("Screen recordings")`, and the table at the end keeps
  its row; else that row goes. (The three names measure 228 pt in the system font at 13 pt, before any padding, and the
  picker has 244 pt.)
- [ ] **Step 6: Commit** `git commit -m "Demo: one picture per meeting state"`

---

### Task 9: Documents and the full check

**Files:** `CHANGELOG.md`, `CLAUDE.md`, `docs/plans/2026-12-23-redesign.md` (only the rows named below).

- [ ] **Step 1: Changelog** under `[Unreleased]`, one line each:
  - Added: "A meeting says when it waits, what it is doing, and why it failed, also after a restart."
  - Added: "A meeting without your microphone keeps saying so."
  - Changed: "Remove Transcription asks first."
  - Changed: "Settings and welcome texts are shorter and name who gets what."
  - Fixed: "A recording that could not start by shortcut now says why in the menu and the History window."
  - Fixed: "The welcome text no longer says that nothing leaves your Mac."
  - Fixed: "Speakers keep their colour, and one without a name is Speaker 3."
  - Fixed: "With Reduce Motion, the pill's bars follow your voice."
- [ ] **Step 2: `CLAUDE.md`.** Commands: the `pages` script. Architecture: `Status/`, `Setup/SettingsText`. Data on disk:
  `status.json`, its lock, who writes it, when a failure is ignored, `save(summaryIsNew:)`. Decisions: failures and a lost
  microphone on disk, Remove Transcription asks, no AI is said on the page, the pill's bars, new texts go through
  `SettingsText` and its test. One State line. Correct any
  sentence there that these changes make wrong.
- [ ] **Step 3: The spec.** Mark in §3.3 which rows went in stage 2 and which wait. Change the places named in "What the
  owner would notice" and "Where the code asks for another way".
- [ ] **Step 4: Full check**

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bash app/pill-film-check.sh "$D/films"
grep -rnE '"[^"]*(nothing leaves your|[Aa]ction items?|[Uu]ntranscribed)' app/Sources/KleothApp --include='*.swift' | grep -vE '//|log\.'
```

Expected: all pass, and the last command prints nothing. The smoke test still finds "Record Shortcut", "Write a note for
each meeting", "Cloud transcription", "Claude Desktop" and "Lighthouse relaunch" (`DemoDirector.swift:47`, `:475-481`). Look at every smoke picture.

- [ ] **Step 5: Privacy check by hand.** Put the 0.9.0 and the new text of every caption that names a receiver side by
  side. For each fact the old one had, note where it is now: in the new line, or in a text that waits for stage 3. A fact
  that is in neither goes back in.
- [ ] **Step 6: Commit** `git commit -m "Docs: states, status.json, texts"`

---

### Task 10: Review and release

- [ ] Independent review of the branch against this page, first the five points of Review Focus. Fix what it finds, each
      fix with a test that failed first where the code is in KleothCore.
- [ ] Merge when CI is green. Release as 0.10.0 by `docs/RELEASING.md` and install it on both Macs.
- [ ] Neither a test nor a picture covers these. Say so in the report to the owner:
      a real failed meeting after a restart; a quit, crash or kill that loses the microphone, in the running app (its parts
      are tested); clicks on Try Again, ✕ and Remove; the two Remove questions; a failed start by shortcut; the alerts for
      the webhook's address and the agent's machine; the open panels; the status words in the consent window and on a
      dictation's page; VoiceOver.
- [ ] Give the user this list, and nothing longer: 1. Turn on VoiceOver and move through three meetings; each row says its
      title and state. 2. Remove a transcription and press Cancel. 3. Read Settings → Meetings and After a Meeting.
      4. Dictate once with Reduce Motion on.

---

## What the owner would notice

Everything that differs from the approved spec, and nothing else. The builder keeps this table true.

| Approved | Now | Reason |
|---|---|---|
| Welcome: "Summaries go to the AI you choose." | "For a summary, the transcript goes to your AI." | The whole transcript goes, and on Automatic nobody chose. |
| Welcome, model step: "The speech model is downloading, 626 MB. You can go on." | "Runs on this Mac. Downloaded once, 626 MB." | The line also shows when the model is there. |
| Welcome: "saved in ~/Kleoth" | the folder in use | It can be another one. |
| Welcome, two points not in the spec: "On-device transcription — free, private, offline", "No account, no sign-up. Your files live in ~/Kleoth." | "Transcribes on this Mac. After the first time, no internet needed.", "No account needed. Your files are in *folder*." | The first was selling, the second could be wrong. |
| Calendar card: "Read on this Mac." | "The title and people's names go to *summary AI* for each summary." Without an AI: "With an AI set up, the title and people's names go to it for each summary." | Both leave the Mac when the AI is not on it. |
| Summary model: "Choose the AI in AI and Keys." | "The transcript goes to *AI*. Choose the AI in Accounts." | That page comes in stage 3, and the old line named the AI. |
| Covers: "*Engine* gets the scene it writes, with product and company names." | "*Engine* gets the scene, with product, project and company names." One sentence when both are the same AI. | It was 31 words with a local server. Project names go too, and 0.9.0 said so. |
| No text for "no AI is set up" | Summary model, covers, rating row and calendar card each say it | "Your AI" would name one that is not there. |
| Reminders: "Ticks in Kleoth don't change it." | Left out until stage 4. Added: "each with the meeting's title, date and link". With "Everyone's" on: "everyone's tasks". | There are no ticks yet, and what each one carries can sync. |
| Agent's machine: "Where your agent runs, and its project." | Under After a Meeting also: "Shared with Check that." | Changing it there changes Check that. |
| Names and spellings: "and to *provider*" | both names when summaries and dictation use different AIs | Both get the list. |
| Overview, Transcription: not in the spec for this stage | "Turns a meeting into text on this Mac, when you ask." when automatic is off; "Not downloaded yet" without the model | The old line was untrue then. |
| "Waiting for another meeting." | "Waiting for its turn." | It can wait for a screen recording, a dictation or a cover. |
| States: Recording, Waiting, Transcribing… | also "Saving…" | Between Stop and the finished sound it is none of them. |
| Failed: a reason | a title above it: "Transcription failed", "Summary failed", "Problem with the sound" | The reason alone doesn't say which step it was. |
| Failed: Try Again | not for a problem with the sound | After a failed stop, Kleoth tries again when it opens. Sound finished after the transcript: transcribe again. |
| Microphone or call audio missing | only the microphone. If only some of it is lost: "Some of your microphone's sound may be missing.", until Kleoth quits | A lost call and a silent one look the same. One failed write is not a lost microphone. |
| Remove Transcription: "Remove the transcript and summary? The audio stays." | under it: "Every saved version goes to the Trash, also one from the Cloud." | The other versions go too. |
| Dark mode: system colours only | red words are lighter, `#FF7A73` | System red is 4.3:1 on a card. |
| No ElevenLabs key: only in the menu bar window's status line | also on the meeting: "Add an ElevenLabs key in Settings first." | Try Again would seem to do nothing. |
| "Screen recordings" in the picker | "Screen" | Three full names need more than 244 pt. |
| All texts of §3.3 | the ten longest, "Use the text around the cursor" and "Note" change in stage 3 | Their details need the popover that comes then. |
| Smallest text 11 pt | only the state line now | The rest changes with each page's rebuild. |
| Summary model with OpenRouter: "Only models your account's data rules allow." | Left out | The list is a fixed choice of makers. Kleoth never reads the account's rules. |
| People files: "Writes a file for each person in your calendar." | "Writes a file for each person in your meetings' calendar events." | Only people from recorded meetings get one. |
| Short dictations: "the text stays as heard." | "the text usually stays as heard." | In the middle of a sentence or over a selection it still goes to the AI. |
| Covers, one AI for both: "Only participants' names are taken out." | "Only the scene has participants' names taken out." | That AI also reads the title and summary, with the names. |
| Webhook: "Sends the title, date, people, …" | "Sends the meeting's details, people, …" | The start time, length, language, link and id go too. |
| Prepare at the start: "Sends the title, people, event notes and context file" | "Sends the title, start time, call app, people, event notes and context file", the file only when there is one | The start time and the call app go too. |
| Preview of what a summary carries: "A sample. Nothing was sent." | the same, without the title of the meeting it was made for; "3 sources", not "3 sources sent" | The sample was not sent, so nothing in it may read as if it was. |
| Welcome, model step: one line naming the AI tools found | "The transcript goes to *summary AI* for the summary. Dictation cleanup has no AI yet: see Settings → Accounts." With both: also "your dictated words and the text around the cursor to *dictation AI* for cleanup". | The tools found are not the ones used, and Codex writes summaries only. |
| Try Again | beside it, what is sent and to whom: "Sends the sound to ElevenLabs again. The transcript goes to *summary AI*." Nothing when nothing leaves the Mac. | A click can send the sound a second time. |
| Try Again | off, with the reason beside it, where it could only fail: no key, no AI, not signed in | A click would only bring the same failure back. |
| Try Again and Summarize when the AI is another one than the page named | nothing is sent: "Summary not sent", under it "The transcript would go to *AI*. Try Again sends it." Orange, not a failure, in the list and the popover too. | On Automatic the AI can change between the look and the click. |
| no text | "Summary out of date. It is from the earlier transcript." with Try Again and ✕. After-meeting actions wait: "Waits for a new summary". | A new transcript is saved before its summary, so the old one can be left beside it. |
| Model rows for summaries and dictation: OpenRouter's list | the chosen AI's own model, or its state ("Not signed in", "None") | The list was shown while another AI was in use. |
| Lengths: "70m 00s" | "1h 10m" from an hour on | Nobody counts seconds in an hour. |
| "No summary" and Summarize beside a failed or running summary | only when nothing runs and no card says it | It was said twice. |
| A task without an owner: a badge "unassigned" | no badge | It names nobody. |
| Accounts and Overview: "No AI provider available — open Settings → Accounts." | "No AI is set up." | It pointed to its own page, and Overview has the button. |
| Welcome, Calendar: "Names each meeting from its event and lists today's next calls in the menu." | the same, then the calendar card's "The title and people's names go to *summary AI* for each summary." | It didn't say that both leave the Mac. |
| First Cloud upload: "42%" in words | the same bar as for a later one | The same work looked different. |

**Moved to stage 3** with the popover they need: the ten longest texts, "Use the text around the cursor", "Clean-up on this
Mac", "Note". **To stage 4:** "Ticks in Kleoth don't change it."
