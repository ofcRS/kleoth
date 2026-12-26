import Combine
import Foundation
import Darwin
import AppKit
import AVFoundation
import EventKit
import SwiftUI
import os
import KleothCore
import KleothCapture

/// A lightweight view-model describing a recently processed meeting,
/// surfaced in the menu bar UI.
public struct RecentMeeting: Identifiable, Sendable, Hashable {
    /// Stable identity = the meeting folder path, so selection survives the
    /// list being re-scanned (the directory watcher reloads on every change).
    public var id: String { directory.path }
    public var title: String
    public var date: String
    /// When the meeting started (parsed from `meta.json`), used for sort order
    /// and for showing a time, not just a day. `nil` for legacy meetings.
    public var startedAt: Date?
    public var directory: URL
    /// Audio length in seconds, when known (from the cost breakdown).
    public var durationSecs: Double?
    /// The meeting folder's total size on disk, when already computed. Sizes are
    /// enumerated off the main actor and patched in after the list paints, so
    /// this is `nil` on first display and fills in as the cache warms.
    public var sizeBytes: Int64?
    /// Transcription quality tier (see `TranscriptTier`); `nil` for legacy meetings.
    public var transcriptTier: String?
    /// False for folders without a transcript yet — raw-audio-only recordings
    /// (processing failed or auto-transcribe is off) and reverted meetings alike.
    /// These can be transcribed in place.
    public var isProcessed: Bool
    /// Whether the folder has a `meta.json` to hold a custom title — true even
    /// for a reverted (untranscribed) meeting, which keeps its identity. Gates
    /// rename, which needs somewhere durable to write the title.
    public var hasMetadata: Bool
    /// True while this meeting is queued for or undergoing background processing
    /// (transcribe/summarize) — rows show a progress spinner instead of status chips.
    public var isTranscribing: Bool
    /// Whether `summary.json` exists. A cover's scene is written from the
    /// summary, never the transcript, so this gates drawing one.
    public var hasSummary: Bool
    /// The meeting's cover picture (`CoverStore.imageURL(in:)`: `cover.jpg`,
    /// else `cover.png`); nil when there is none.
    public var coverImageURL: URL?
    /// That picture's modification date. A New Cover keeps the same URL, so
    /// this is the field that changes the value — and with it
    /// `onChange(of: recentMeetings)` and the thumbnail cache key.
    public var coverModifiedAt: Date?
    /// Its `status.json`: the last failure, a microphone that was not recorded.
    public var status: MeetingStatus

    public init(
        title: String,
        date: String,
        startedAt: Date? = nil,
        directory: URL,
        durationSecs: Double? = nil,
        sizeBytes: Int64? = nil,
        transcriptTier: String? = nil,
        isProcessed: Bool = true,
        hasMetadata: Bool = true,
        isTranscribing: Bool = false,
        hasSummary: Bool = false,
        coverImageURL: URL? = nil,
        coverModifiedAt: Date? = nil,
        status: MeetingStatus = .init()
    ) {
        self.title = title
        self.date = date
        self.startedAt = startedAt
        self.directory = directory
        self.durationSecs = durationSecs
        self.sizeBytes = sizeBytes
        self.transcriptTier = transcriptTier
        self.isProcessed = isProcessed
        self.hasMetadata = hasMetadata
        self.isTranscribing = isTranscribing
        self.hasSummary = hasSummary
        self.coverImageURL = coverImageURL
        self.coverModifiedAt = coverModifiedAt
        self.status = status
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(directory) }
}

/// Owns the `Recorder` and the meeting pipeline, exposing observable
/// recording state to the SwiftUI menu-bar interface.
///
/// The controller deliberately outlives any view: recording state, the
/// capture `Recorder`, and the processing pipeline all live here so a session
/// survives popover dismissal. All mutable state is confined to the main
/// actor; long-running work (`transcribe`, `summarize`) runs on the
/// cooperative pool inside `async` methods and hops back here to publish
/// results.
@MainActor
public final class RecordingController: ObservableObject {
    /// The single app-lifetime controller, so out-of-view entry points
    /// (App Intents, the `kleoth://` URL scheme, the global hotkey) can drive
    /// recording without a view. Set in `init`.
    public private(set) static var shared: RecordingController?

    // MARK: - Published state

    @Published public var isRecording: Bool = false
    @Published public var statusMessage: String = "Idle"
    @Published public var recentMeetings: [RecentMeeting] = []

    /// False when the meetings folder is there and can't be read, or can't be made.
    @Published public private(set) var isFolderReadable = true

    /// The running meeting's fixed start, or nil — mirrors `activeRecordingStartedAt`
    /// for observers (the pill's meeting backdrop, phase 2's detector environment).
    @Published public private(set) var recordingSince: Date?

    @Published public var consentAcknowledged: Bool = false

    /// Bumped by `start()` each time it refuses because the recording-consent
    /// notice was never acknowledged. The refusal's `statusMessage` shows only
    /// in the popover: the global hotkey and `kleoth://record|toggle` have no
    /// view of their own, and the Start Recording intent's dialog can say why
    /// but offers nothing to acknowledge. So the always-mounted menu-bar label
    /// observes this counter and brings the "Before you record" window
    /// forward — this controller has no SwiftUI environment to open it from.
    /// A counter rather than a flag, so a repeat refusal (the hotkey pressed
    /// again) brings an already-open window back to the front.
    @Published public private(set) var consentRequest: Int = 0

    /// The user's display name, used to label their own voice (`speaker_0`) in
    /// every transcript and summary instead of the generic "You". Captured during
    /// first-run onboarding and editable there; empty means fall back to "You".
    @Published public var userName: String = ""

    /// Whether the first-run onboarding window should auto-open at launch. True
    /// only for a genuinely fresh install: set false once onboarding completes (or
    /// is skipped), and — critically — never shown to an existing install that has
    /// already acknowledged consent, so upgraders aren't ambushed by a welcome flow.
    @Published public var needsOnboarding: Bool = false

    /// True while any transcription/summarization work is queued or in flight.
    /// Mirrors `processingPaths.isEmpty` — purely informational now: processing
    /// happens in the background and never locks the record button.
    @Published public private(set) var isProcessing: Bool = false

    /// Meeting folders queued for or undergoing background processing, by
    /// standardized path. Drives the per-row "Transcribing…" spinners in the
    /// popover and History lists. In-memory only: if the app quits mid-run the
    /// folder simply resurfaces as "Untranscribed" on next launch.
    @Published public private(set) var processingPaths: Set<String> = []

    /// What is being done with each of `processingPaths`, by standardized
    /// path: saved, waiting in the queue, transcribed or summarized. A meeting
    /// says its own work, never another meeting's status line.
    @Published private(set) var meetingWork: [String: MeetingWork] = [:]

    /// Why the last recording did not start; nil again when a start is tried.
    @Published public private(set) var startFailure: String?

    /// What is true of a meeting only now, by standardized path, and a failure
    /// that `status.json` could not take (`report(_:in:busy:)`). Every other
    /// failure is in `status.json`. Cleared when a new attempt on that folder
    /// starts, on dismiss, and when the folder is trashed.
    @Published public private(set) var meetingErrors: [String: String] = [:]

    /// A side of the meeting that can never be read (its lane kept as
    /// `<lane>.recording.damaged.aac`, no `.m4a`): shown where `meetingErrors`
    /// is when that holds nothing, and NOT cleared by a new attempt (the side
    /// stays missing from every transcript). Set at the stop and by the launch
    /// pass, read again from the folder at each list load
    /// (`UnfinishedMeetingRecovery.unusableLanes`); a dismiss hides it for
    /// this launch.
    @Published private var laneNotes: [String: String] = [:]
    @Published private var dismissedLaneNotes: Set<String> = []

    /// Meetings, by standardized path, for this launch only: a failure
    /// dismissed while `status.json` could not be written; a microphone with
    /// failed writes that still left some sound; a lost microphone that
    /// `status.json` could not take; an out-of-date summary's note closed.
    @Published private var hiddenFailures: Set<String> = []
    @Published private var hiddenOutdatedSummaries: Set<String> = []
    @Published private var microphonePartlyLost: Set<String> = []
    @Published private var microphoneLostInMemory: Set<String> = []

    private let statusStore = MeetingStatusStore()

    /// Whether Kleoth has full calendar access, enabling meetings to be named
    /// from the overlapping calendar event. Opt-in (see `requestCalendarAccess`).
    /// Always false on a demo launch.
    @Published public var calendarAuthorized: Bool = false

    /// Calendar access never asked for (`.notDetermined`): the popover's
    /// one-time suggestion and onboarding's row may ask. False on a demo launch.
    @Published public private(set) var calendarAccessUndetermined: Bool = false

    /// Today's next events for the popover's Up next (personal-context design
    /// §1): in progress or later today, meetings first. Empty
    /// without access. Refreshed off the main actor by `refreshUpcomingEvents()`.
    @Published private(set) var upcomingEvents: [CalendarLookup.Upcoming] = []

    /// Fractional progress (0…1) while the on-device transcription model is
    /// downloading at launch; `nil` when idle or already available.
    @Published public var modelDownloadProgress: Double?

    /// What a click in the window, or a link, could not do: the window says it, over its list, until ✕ or a click that works.
    @Published var windowMessage: String?

    /// Fractional upload progress (0…1) while a SOTA (ElevenLabs Scribe)
    /// transcription's audio is being uploaded; `nil` when not uploading. Scribe
    /// then transcribes server-side with no further progress, so once this
    /// reaches 1.0 it clears and the UI shows an indeterminate "transcribing"
    /// phase driven by `isProcessing`.
    @Published public var transcriptionProgress: Double?

    /// Bumped whenever a displayed meeting's on-disk content changes in place
    /// (speaker rename, re-transcribe, re-summarize). An open `MeetingDetailView`
    /// observes this to reload from disk reactively, so edits appear immediately
    /// instead of only after the app is relaunched. A pure speaker rename changes
    /// no field of the `RecentMeeting` value (same title/cost/tier), and the
    /// detail's view identity is pinned with `.id`, so neither `onAppear` nor an
    /// `onChange(of:)` on the meeting would otherwise refire — hence this signal.
    @Published public var contentRevision: Int = 0

    // MARK: - Owned collaborators

    /// The capture recorder. Type-erased because `Recorder` requires macOS
    /// 14.4 and this class is unconditionally available; only ever populated
    /// and used inside `if #available(macOS 14.4, *)` blocks.
    private var recorderBox: AnyObject?

    /// Directory of the in-progress recording (created on `start`).
    private var activeRecordingDir: URL?

    /// The in-progress recording's `.recording` marker, its lock held from
    /// `start()` until the stop has finished (`UnfinishedMeeting`): a folder
    /// left with it is finished by the next launch. Nil when it could not be
    /// made (the recording goes on; the launch pass then judges by the
    /// lanes' age).
    private var activeCaptureMarker: UnfinishedMeetingMarker?

    /// The quit's stop of a meeting (`beginTerminationStop`): the reply it
    /// owes `applicationShouldTerminate`, and its budget timer.
    private var terminationCompletion: (@MainActor () -> Void)?
    private var terminationTimeout: Task<Void, Never>?
    /// The quit's meeting marker, its lock held until the process ends.
    private var terminationMarker: UnfinishedMeetingMarker?
    /// The quit's own meeting (the one recording when it came) is done or
    /// left for the next launch; the reply also waits for `stopsInFlight`.
    private var terminationOwnStopDone = true
    /// The app is quitting (`beginTerminationStop`): a stop still finishing
    /// keeps its marker for the next launch and queues nothing.
    private var isTerminating = false

    /// Stops between `endActiveRecording` and their end (`stop()`), by folder
    /// path: a quit meanwhile writes their `meta.json` with the context the
    /// stop read and waits for them within its budget.
    private var stopsInFlight: [String: StopInFlight] = [:]
    private struct StopInFlight {
        let dir: URL
        let startedAt: Date
        let context: MeetingContext
    }

    /// A stopped meeting is still being saved (its lanes finished, its
    /// `meeting.m4a` combined, its `meta.json` written): the quit dialog
    /// says so.
    @Published public private(set) var isSavingMeeting = false

    /// Something is transcribing or summarizing besides a meeting being
    /// saved (`isSavingMeeting`, whose folder `processingPaths` also holds).
    public var isProcessingBeyondSaving: Bool {
        !processingPaths.subtracting(stopsInFlight.keys).isEmpty
    }

    /// Folders `UnfinishedMeetingRecovery` is working on right now (the
    /// launch pass, or a Transcribe on a leftover the pass has not reached):
    /// the other one waits.
    private var recoveringFolders: Set<String> = []

    /// UserDefaults: the meeting folders (standardized paths) the launch pass
    /// or a leftover's Transcribe has already handed to transcription, so no
    /// later launch hands one over again (a marker that could not be removed,
    /// a lane read at a later launch). Pruned of folders that are gone.
    static let unfinishedHandOffKey = "dev.kleoth.unfinishedMeetingHandOff"

    /// How long a quit waits for a meeting's audio to be finished and
    /// combined before the app goes anyway: the screen recording's
    /// `finalizeTimeout`, and the two waits run side by side. The lanes are
    /// closed and `meta.json` written before the wait starts; what does not
    /// fit (a combine runs about 90× real time, probed: 10 min of meeting in
    /// 6.4 s, so about 7 minutes fit) is done at the next launch.
    static let quitBudgetSeconds: Double = 5

    /// Wall-clock time the in-progress recording began (for `startedAt`).
    private var activeRecordingStartedAt: Date?

    /// How the in-progress recording was started (`start(origin:)`); `stop()`
    /// writes it into the meeting's context (`started_from`).
    private var activeRecordingOrigin: MeetingStartOrigin = .menu

    /// The origin of the start that `start()` last refused for consent, until
    /// a start succeeds. The "Before you record" window that refusal brings up
    /// starts with it (`consentWindowOrigin`), so a meeting begun by accepting
    /// an offer is still `offer` — and the hotkey's still `shortcut` — after
    /// the window asked (meetings-in-the-pill §3.2.6). The guard itself stays
    /// in `start()`; this only remembers who asked.
    private var consentRefusedOrigin: MeetingStartOrigin?

    /// The origin the "Before you record" window's start passes: that of the
    /// start it stands in for, `.menu` when there is none.
    var consentWindowOrigin: MeetingStartOrigin { consentRefusedOrigin ?? .menu }

    /// The calendar event the in-progress recording was started for (an Up
    /// next row's Record): `stop()` pins it in the calendar lookup, so the
    /// meeting gets that event even when it was started early.
    private var activeRecordingEvent: CalendarEventKey?

    /// The event of the start `start()` last refused for consent, with
    /// `consentRefusedOrigin`: the "Before you record" window's start carries it.
    private var consentRefusedEvent: CalendarEventKey?

    /// The event the "Before you record" window's start passes.
    var consentWindowEvent: CalendarEventKey? { consentRefusedEvent }

    /// The "Before you record" window closed (review round item 4): the
    /// refused start's event goes with it, so a later start from that window
    /// (or anywhere) pins nothing it didn't ask for. The origin stays: it only
    /// says who asked.
    func consentWindowClosed() {
        consentRefusedEvent = nil
    }

    /// The meeting's app / service / window title / mic seconds for a
    /// (startedAt, stoppedAt) span — set by `MeetingDetectionController`;
    /// `stop()` reads it synchronously, before the detector hears the meeting
    /// end. Nil (no detection controller): the context carries only the origin
    /// and the calendar.
    var meetingContextProvider: ((Date, Date) -> MeetingContext)?

    /// Watches the output directory so externally-created meetings (the CLI, a
    /// second instance) and our own saves keep `recentMeetings` current without
    /// relying on view lifecycle. See `startWatchingOutputDir()`.
    private var outputDirWatcher: DispatchSourceFileSystemObject?

    /// Coalesces bursts of file-system events into a single reload (the pipeline
    /// writes several files per save, which would otherwise trigger a re-scan +
    /// re-probe storm). See `scheduleReload()`.
    private var pendingReload: DispatchWorkItem?

    /// Caches each meeting audio file's wall-clock duration by path, so repeated
    /// list reloads don't re-open every audio file from disk on the main actor.
    /// A meeting folder's audio never changes duration once written — except a
    /// `meeting.m4a` the launch repair rebuilds, which drops its entry
    /// (`repairCombinedAudio(in:)`).
    private var durationCache: [String: Double] = [:]

    /// The launch pass that rebuilds `meeting.m4a` files the combine up to
    /// 0.5.7 wrote at the wrong rate (`repairCombinedAudioAtLaunch()`).
    private var combinedAudioRepair: Task<Void, Never>?

    /// Caches each meeting folder's total on-disk size by standardized path.
    /// Unlike audio durations, a folder's size *does* change (transcription
    /// writes artifacts, variants come and go), so mutation sites call
    /// `invalidateFolderSize` rather than keeping entries forever.
    private var sizeCache: [String: Int64] = [:]

    /// Per-folder invalidation generation. A `folderSizeBytes` walk captures
    /// the epoch when it starts; `applyFolderSizes` drops its result if the
    /// folder was invalidated meanwhile, so a walk that raced a mutation can
    /// never re-cache the stale pre-mutation size.
    private var sizeEpoch: [String: Int] = [:]

    /// Folders whose size enumeration is currently in flight, so bursts of list
    /// reloads never spawn duplicate walks over the same directory.
    private var sizingPaths: Set<String> = []

    /// Serializes background pipeline runs in submission order. Each on-device
    /// run loads its own ~600 MB WhisperKit model, so two at once would double
    /// memory and contend for the ANE; a strict FIFO keeps exactly one engine
    /// alive while letting any number of meetings queue up behind it.
    private var pipelineQueueTail: Task<Void, Never>?

    /// Capture observers (`MeetingCaptureEvent`), called on the main actor.
    private var captureObservers: [@MainActor (MeetingCaptureEvent) -> Void] = []

    func addCaptureObserver(_ observer: @escaping @MainActor (MeetingCaptureEvent) -> Void) {
        captureObservers.append(observer)
    }

    private func notifyCapture(_ event: MeetingCaptureEvent) {
        for observer in captureObservers { observer(event) }
    }

    /// The live meters, `.zero` between meetings (`Recorder.levels`). Reads
    /// `recorderBox` afresh on every call, so a level poll never holds a
    /// `Recorder` across ticks: `stop()` clears the box before its detached
    /// finalize, and from then on this is `.zero`.
    var meetingLevels: AudioLevels {
        if #available(macOS 14.4, *), let recorder = recorderBox as? Recorder { return recorder.levels }
        return .zero
    }

    /// Finds each listed meeting's cover picture and summary
    /// (`loadRecentMeetings`) — the same checks `CoverController` draws by.
    private let coverStore = CoverStore()

    private let log = Logger(subsystem: "dev.kleoth", category: "RecordingController")

    /// Credentials and settings are resolved lazily and refreshed from the
    /// Keychain so the user can edit them at runtime via `SettingsView`.
    public private(set) var settings: KleothCore.Settings
    public private(set) var credentials: Credentials

    /// What the AI providers resolve to right now (Settings footer, popover,
    /// onboarding). Refreshed on init, after every provider setting change and
    /// when the app becomes active.
    @Published public private(set) var providerStatus: ProviderStatus?

    /// The one in-flight provider re-detection, so a burst of setting writes
    /// (`SettingsView.commitAll()`) collapses into a single pass.
    private var providerRefreshTask: Task<Void, Never>?

    /// Re-resolves both tasks and publishes the result — but only when it
    /// differs. Settings polls this every 5 s while it is open, and an
    /// unconditional assignment would invalidate every observer (the menu-bar
    /// label, the popover, History) five times a minute for an identical value.
    public func refreshProviderStatus() async {
        // Detection spawns `claude`/`codex` and probes a local server; a demo
        // launch shows finished meetings and needs none of it. Nor do settings
        // that can't be read: the pick and the keys are in them, and the
        // status would name a provider the user may not use (the read that
        // gets through refreshes it, `settingsReloaded`).
        guard !DemoMode.isOn, Keychain.isAvailable else { return }
        let status = await AppConfig.providerStatus()
        // The Settings `.task` poll is cancelled on a page switch or when the
        // window closes — possibly mid-probe, and a cancelled probe reports
        // false negatives (a CLI that never got to answer reads as missing).
        // Never publish a snapshot gathered under cancellation.
        guard !Task.isCancelled else { return }
        guard status != providerStatus else { return }
        providerStatus = status
    }

    // MARK: - Init

    public init() {
        // The overlay of the user's values from the Keychain — or, while the
        // settings item is still being read (or can't be), config.json's with
        // every automatic feature off (`AppConfig.settings()`). Never a
        // Keychain read here: it runs off the main thread (`SettingsAccess`),
        // and `settingsReloaded()` takes its result.
        self.settings = AppConfig.settings()
        self.credentials = AppConfig.credentials()
        // Consent, the user's name and onboarding are decided only from
        // settings that were read (`applyFirstRunFacts`): until then consent
        // reads as not given for this launch, nothing is saved, and the
        // welcome window does not open.
        applyFirstRunFacts()
        loadRecentMeetings()
        startWatchingOutputDir()
        Task { await refreshProviderStatus() }
        refreshCalendarStatus()
        Self.shared = self
        // Fetch the on-device transcription model in the background so a meeting
        // never waits on (or times out during) a ~600 MB first-run download.
        Task { await prewarmTranscriptionModel() }
    }

    /// Consent was acknowledged this launch while the settings could not be
    /// read: it counts for this launch, and is saved once they can be
    /// (`SettingsFirstRun.savesConsent`).
    private var consentGivenWhileUnreadable = false
    /// The first-run facts were decided from settings that were read: once
    /// per launch, so a later reload never reopens the welcome window.
    private var firstRunDecided = false

    /// Decides consent, onboarding and the user's name from the stored
    /// values — only once the settings item was read (`SettingsFirstRun`). A
    /// read that failed decides nothing: an update's denied prompt never
    /// opens the welcome window, and its Done never saves over the item.
    /// `-KleothSimulateFirstRun YES` reads both facts as not done; its
    /// welcome window waits for the read too, so the name it shows is the
    /// stored one.
    private func applyFirstRunFacts() {
        guard !firstRunDecided,
              let facts = SettingsFirstRun.decide(
                  availability: Keychain.availability,
                  storedConsent: Keychain.get(Keychain.Account.consentAcknowledged),
                  storedOnboarding: Keychain.get(Keychain.Account.onboardingCompleted),
                  simulating: Self.simulatesFirstRun,
                  acknowledgedThisSession: consentGivenWhileUnreadable
              )
        else { return }
        firstRunDecided = true
        consentAcknowledged = facts.consentAcknowledged
        userName = Keychain.get(Keychain.Account.userName) ?? ""
        // Onboard only a fresh install. An existing user who has already
        // acknowledged consent has clearly been through the app before, so they
        // must NEVER see the first-run flow even though they predate the
        // `onboarding_completed` flag (which didn't exist when they installed).
        needsOnboarding = facts.needsOnboarding
        if facts.savesConsent {
            Keychain.set("true", Keychain.Account.consentAcknowledged)
        }
        consentGivenWhileUnreadable = false
    }

    /// The settings item was read (`SettingsReload`): at launch, or after a
    /// read that failed. Everything this controller holds from the settings
    /// is read again — the values, consent and onboarding, the meetings
    /// folder and its list, the providers — and a meeting recorded while
    /// they could not be read is brought into the meetings folder, finished
    /// if a quit or crash cut it, and transcribed if auto-transcribe turns
    /// out on (`bringHomeMeetingsRecordedWhileUnreadable`).
    func settingsReloaded() {
        let previousFolder = settings.outputDir.standardizedFileURL
        refreshConfiguration()
        applyFirstRunFacts()
        // The refusals pinned meanwhile no longer hold.
        meetingErrors = meetingErrors.filter { $0.value != Self.settingsUnreadableMessage }
        if statusMessage == Self.settingsUnreadableMessage { statusMessage = "Idle" }
        AppConfig.rememberOutputDir(settings.outputDir)
        loadRecentMeetings()
        if settings.outputDir.standardizedFileURL != previousFolder {
            startWatchingOutputDir()
        }
        providerSettingsChanged()
        // Before the launch work that waited for the read (its recovery pass
        // then finds a moved leftover in the meetings folder).
        bringHomeMeetingsRecordedWhileUnreadable()
    }

    // MARK: - Meetings recorded while the settings could not be read

    /// UserDefaults: meeting folders (standardized paths) STARTED while the
    /// settings could not be read, kept across launches until each is in the
    /// meetings folder and handed on. Written at the start, so a quit or a
    /// crash before the stop is covered too.
    static let recordedWhileUnreadableKey = "dev.kleoth.settings.recordedWhileUnreadable"

    /// A meeting recorded while the settings could not be read that could
    /// not be moved into the meetings folder: the menu says where it is.
    struct MeetingLeftOutside: Identifiable, Equatable {
        let path: String
        let reason: String
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
    }

    @Published private(set) var meetingsLeftOutside: [MeetingLeftOutside] = []

    private static var recordedWhileUnreadable: [String] {
        UserDefaults.standard.stringArray(forKey: recordedWhileUnreadableKey) ?? []
    }

    private static func saveRecordedWhileUnreadable(_ paths: [String]) {
        if paths.isEmpty {
            UserDefaults.standard.removeObject(forKey: recordedWhileUnreadableKey)
        } else {
            UserDefaults.standard.set(paths, forKey: recordedWhileUnreadableKey)
        }
    }

    /// A meeting started while the settings can't be read: it records into
    /// the withheld settings' folder, which may not be the user's.
    private static func noteRecordedWhileUnreadable(_ dir: URL) {
        guard !DemoMode.isOn else { return }
        let path = dir.standardizedFileURL.path
        var paths = recordedWhileUnreadable
        guard !paths.contains(path) else { return }
        paths.append(path)
        saveRecordedWhileUnreadable(paths)
    }

    /// "Dismiss" on a meeting left outside: Kleoth stops looking after it
    /// (the folder stays where it is).
    func dismissMeetingLeftOutside(_ meeting: MeetingLeftOutside) {
        meetingsLeftOutside.removeAll { $0.path == meeting.path }
        Self.saveRecordedWhileUnreadable(Self.recordedWhileUnreadable.filter { $0 != meeting.path })
    }

    /// Brings every meeting recorded while the settings could not be read
    /// into the meetings folder the settings name (`SettingsRelocation`): one
    /// rename each, never over anything, never a copy. A meeting still
    /// recording or being saved waits for its stop; one that can't be moved
    /// (a folder of that name already there, another disk) stays where it is
    /// and the menu says where (`meetingsLeftOutside`). One in the folder is
    /// then finished if a quit or crash cut it (the recovery pass, which
    /// hands it on as a stop would) or, with auto-transcribe on, transcribed.
    private func bringHomeMeetingsRecordedWhileUnreadable() {
        guard Keychain.isAvailable, !DemoMode.isOn else { return }
        let entries = Self.recordedWhileUnreadable
        guard !entries.isEmpty else {
            meetingsLeftOutside = []
            return
        }
        let home = settings.outputDir.standardizedFileURL.path
        var busy = Set(stopsInFlight.keys).union(processingPaths).union(recoveringFolders)
        if let active = activeRecordingDir { busy.insert(active.standardizedFileURL.path) }
        var keep: [String] = []
        var left: [MeetingLeftOutside] = []
        var arrived: [URL] = []
        for path in entries {
            let name = (path as NSString).lastPathComponent
            let plan = SettingsRelocation.plan(folder: path, home: home, busy: busy) {
                FileManager.default.fileExists(atPath: $0)
            }
            switch plan {
            case .gone:
                log.notice("recorded while unreadable: \(name, privacy: .public) is gone; forgotten")
            case .wait:
                keep.append(path)
            case .home:
                arrived.append(URL(fileURLWithPath: path, isDirectory: true))
            case .move(let destination):
                switch SettingsRelocation.move(path, to: destination) {
                case .moved(let target):
                    log.notice("recorded while unreadable: \(name, privacy: .public) moved into the meetings folder")
                    rekeyMeetingNotes(from: path, to: target)
                    arrived.append(URL(fileURLWithPath: target, isDirectory: true))
                case .nameTaken:
                    log.error("recorded while unreadable: \(name, privacy: .public) not moved, the name is taken")
                    keep.append(path)
                    left.append(MeetingLeftOutside(
                        path: path, reason: "Your meetings folder already has a folder with this name."))
                case .otherVolume:
                    log.error("recorded while unreadable: \(name, privacy: .public) not moved, another disk")
                    keep.append(path)
                    left.append(MeetingLeftOutside(
                        path: path, reason: "Your meetings folder is on another disk. Move it there in Finder."))
                case .failed(let code):
                    log.error("recorded while unreadable: \(name, privacy: .public) not moved, errno \(code, privacy: .public)")
                    keep.append(path)
                    left.append(MeetingLeftOutside(path: path, reason: "It could not be moved (error \(code))."))
                }
            }
        }
        Self.saveRecordedWhileUnreadable(keep)
        meetingsLeftOutside = left
        guard !arrived.isEmpty else { return }
        loadRecentMeetings()
        Task { [weak self] in
            for dir in arrived { await self?.handOnArrived(dir) }
        }
    }

    /// A meeting's in-memory notes follow its folder.
    private func rekeyMeetingNotes(from old: String, to new: String) {
        if let error = meetingErrors.removeValue(forKey: old) { meetingErrors[new] = error }
        if let note = laneNotes.removeValue(forKey: old) { laneNotes[new] = note }
        for set in Self.noteSets where self[keyPath: set].remove(old) != nil { self[keyPath: set].insert(new) }
    }

    private static let noteSets: [ReferenceWritableKeyPath<RecordingController, Set<String>>] = [
        \.dismissedLaneNotes, \.hiddenFailures, \.hiddenOutdatedSummaries, \.microphonePartlyLost, \.microphoneLostInMemory,
    ]

    /// A meeting recorded while unreadable, now in the meetings folder: a
    /// quit's or crash's leftover goes through the recovery pass (which
    /// hands it on once, as its stop would have); a saved one is transcribed
    /// if auto-transcribe is on (it was withheld as off when it stopped).
    private func handOnArrived(_ dir: URL) async {
        let leftover = await Task.detached(priority: .utility) { UnfinishedMeetingRecovery.isCandidate(dir) }.value
        if leftover {
            await recoverUnfinishedMeeting(dir)
            return
        }
        guard settings.autoTranscribe, !isProcessingMeeting(dir),
              let meeting = recentMeetings.first(where: { $0.directory.standardizedFileURL == dir.standardizedFileURL }),
              !meeting.isProcessed else { return }
        log.notice("recorded while unreadable: \(dir.lastPathComponent, privacy: .public) queued for transcription (auto-transcribe)")
        await transcribeOnDevice(meeting, onlyWithoutTranscript: true)
    }

    /// The line a meeting action shows while the settings can't be read.
    static let settingsUnreadableMessage =
        "Kleoth can't read its settings yet. Choose Allow Access in the Kleoth menu, then try again."

    /// While the settings can't be read, nothing that depends on them runs
    /// (design §B): a transcript in the wrong language, a summary from a
    /// provider the user never picked, "You" for their name, a missed cover
    /// or after-meeting action. The action says why, on the meeting (memory
    /// only, cleared by the next attempt), and nothing is written.
    private func refusedUntilSettingsReadable(_ dir: URL?) -> Bool {
        guard !Keychain.isAvailable else { return false }
        report(.passing(Self.settingsUnreadableMessage), in: dir)
        return true
    }

    /// Whether this launch was started with `-KleothSimulateFirstRun YES`
    /// (`1` and `true` work too), e.g. `pkill -x Kleoth; open -a Kleoth --args
    /// -KleothSimulateFirstRun YES` — quit Kleoth first: `--args` reaches only
    /// a new process. Consent and onboarding then read as not done, so the
    /// first-run flows — the welcome window, Skip, the consent card, the
    /// "Before you record" window — can be exercised on a Mac that consented
    /// long ago, short of a second macOS account.
    ///
    /// Launch-only by construction: it is read from the argument domain alone,
    /// never through `UserDefaults.standard.bool(forKey:)`, which would also
    /// honour a value left behind by `defaults write`. It writes nothing — the
    /// stored consent and onboarding values stay as they are. (Acknowledging
    /// consent or finishing onboarding during such a launch still saves, as
    /// those actions always do.) The provider-pick migration in
    /// `AppConfig.mergeSettingsFromKeychain` still reads the real values: it is
    /// a data migration, not a first-run flow.
    private static var simulatesFirstRun: Bool {
        let value = UserDefaults.standard
            .volatileDomain(forName: UserDefaults.argumentDomain)["KleothSimulateFirstRun"]
        return (value as? Bool) == true
            || (value as? String).map { ["yes", "1", "true"].contains($0.lowercased()) } == true
    }

    // MARK: - Calendar auto-naming (opt-in)

    /// Requests full calendar access so meetings can be named from the calendar
    /// event you're in. Only ever on the user's click — Settings, the
    /// popover's suggestion, onboarding's Calendar row — never automatically,
    /// and never on a demo launch (its copy has no calendar usage string).
    public func requestCalendarAccess() async {
        guard !DemoMode.isOn else { return }
        let granted = (try? await EKEventStore().requestFullAccessToEvents()) ?? false
        refreshCalendarStatus()
        calendarAuthorized = granted
        statusMessage = granted
            ? "Calendar access granted — meetings will be named from your events."
            : "Calendar access was not granted."
        if granted { await refreshUpcomingEvents() }
    }

    /// Re-reads the calendar authorization (a class-level status read: no
    /// store, no prompt) — at launch, when the popover opens and after a
    /// request. Access can change in System Settings while Kleoth runs.
    public func refreshCalendarStatus() {
        guard !DemoMode.isOn else { return }    // no access, or what `showInDemo` set
        let status = EKEventStore.authorizationStatus(for: .event)
        if calendarAuthorized != (status == .fullAccess) { calendarAuthorized = (status == .fullAccess) }
        if calendarAccessUndetermined != (status == .notDetermined) { calendarAccessUndetermined = (status == .notDetermined) }
        if !calendarAuthorized, !upcomingEvents.isEmpty { upcomingEvents = [] }
    }

    /// Calendar access was asked for and refused (or is restricted): Settings
    /// offers System Settings instead of a request that can no longer prompt.
    public var calendarAccessRefused: Bool {
        DemoMode.isOn ? demoCalendarRefused : !calendarAuthorized && !calendarAccessUndetermined
    }
    private var demoCalendarRefused = false

    /// Reloads `upcomingEvents` off the main actor (the rest of today, read
    /// from the app's one store on its queue). Empty without access.
    public func refreshUpcomingEvents() async {
        refreshCalendarStatus()
        guard calendarAuthorized else { return }
        let events = await CalendarLookup.upcoming(from: Date())
        if events != upcomingEvents { upcomingEvents = events }
    }

    /// The personal-context block a pipeline run's summary carries: none
    /// without a summary or a folder, else `AppConfig.personalContextBlock`
    /// (nil with the switch off or nothing to send).
    private func personalContextBlock(summarizing: Bool, meetingDir: URL?, metadata: MeetingMetadata) async -> PersonalContextBlock? {
        guard summarizing, let meetingDir else { return nil }
        return await AppConfig.personalContextBlock(meetingDir: meetingDir, metadata: metadata)
    }

    /// The calendar event a recording that ran from `date` to `recordingEnd`
    /// (nil: only its start is known) belongs to: in `finished`, what was read
    /// during the call, else in one read that ends after 3 s
    /// (`MeetingCalendar.atStop`). `service` = the detected one, whose link in
    /// an event wins; `pinned` = the event a Record in Next started it for,
    /// which wins while it is near the recording. Only with calendar access
    /// already granted: no EventKit call at all otherwise, and never a
    /// request. Read off the main actor, from the app's one store.
    private func calendarMeetingInfo(_ finished: CalendarEvents? = nil, at date: Date, service: String? = nil,
                                     pinned: CalendarEventKey? = nil, recordingEnd: Date? = nil) async -> CalendarLookup.Info? {
        let isAuthorized = calendarAuthorized
        return await MeetingCalendar.atStop(finished) {
            isAuthorized ? await CalendarLookup.events(near: date, pinned: pinned) : nil
        } pick: {
            $0.best(at: date, service: service, pinned: pinned, recordingEnd: recordingEnd)
        }
    }

    // MARK: - Check that (live-check design §3.2–§3.3)

    /// What "Check that" may read about the meeting that is recording: its
    /// folder, its tail, when it started, where it happens, and its calendar
    /// event (only with access already given; never a request).
    struct LiveMeetingFacts {
        var directory: URL
        var startedAt: Date
        var tail: LiveTail?
        var context: MeetingContext
        var calendar: CalendarLookup.Info?
        /// The event the call's page shows: the clicked one, however far ahead.
        var pageEvent: CalendarLookup.Info?
        /// The device the capture was started with; nil or empty: the system's input.
        var inputDeviceId: String?
    }

    /// The recording meeting's calendar, read once (`liveMeetingFactsLookingUpCalendar`).
    private let liveCalendar = MeetingCalendar()

    /// nil when no meeting records. `tail` is nil when the meeting started
    /// with the feature off. `calendar` is chosen from what was read for this
    /// meeting (`liveMeetingFactsLookingUpCalendar`); this call reads no
    /// calendar itself, so a press never waits on EventKit on the main thread
    /// (review round item 12).
    func liveMeetingFacts() -> LiveMeetingFacts? {
        guard isRecording, #available(macOS 14.4, *),
              let recorder = recorderBox as? Recorder,
              let directory = activeRecordingDir, let startedAt = activeRecordingStartedAt
        else { return nil }
        let context = meetingContextProvider?(startedAt, Date()) ?? MeetingContext()
        let facts = LiveMeetingFacts(directory: directory, startedAt: startedAt, tail: recorder.liveTail, context: context,
                                     inputDeviceId: recorder.inputDeviceId)
        return Self.facts(facts, liveCalendar.finished(LiveCall.id(directory)), pinned: activeRecordingEvent)
    }

    /// The meeting's event and its page's, chosen from what was read, with the app known by now.
    private static func facts(_ facts: LiveMeetingFacts, _ events: CalendarEvents?, pinned: CalendarEventKey?) -> LiveMeetingFacts {
        var facts = facts
        let now = Date(), service = facts.context.service
        facts.calendar = events?.best(at: facts.startedAt, service: service, pinned: pinned, recordingEnd: now)
        facts.pageEvent = events?.onPage(at: facts.startedAt, service: service, pinned: pinned, now: now)
        return facts
    }

    /// ``liveMeetingFacts()`` after the calendar was read, off the main actor
    /// and once for the meeting: Check that's setup and preparation, and the
    /// call's page. No read without access.
    func liveMeetingFactsLookingUpCalendar() async -> LiveMeetingFacts? {
        guard let facts = liveMeetingFacts() else { return nil }
        guard calendarAuthorized else { return facts }
        let start = facts.startedAt, pinned = activeRecordingEvent
        let events = await liveCalendar.events(for: LiveCall.id(facts.directory)) { await CalendarLookup.events(near: start, pinned: pinned) }
        return Self.facts(facts, events, pinned: pinned)
    }

    /// Calendar naming for a meeting that has no stop-time naming: a folder
    /// recorded before `stop()` wrote `meta.json` for every meeting (or whose
    /// write failed), or one whose stored title is still a placeholder (the
    /// event may exist now). Re-queries the event overlapping the start time.
    /// A deleted event simply keeps the placeholder title; a real
    /// (non-placeholder) title is never overwritten. `otherAttendees` goes
    /// with `participants` (the one-to-one rule), nil without an event.
    /// `facts`: the whole lookup, which fills a stored context that has no
    /// calendar fields (`MeetingContext.recovered`, review round item 6).
    private func recoveredCalendarNaming(
        title: String,
        startedAt: Date
    ) async -> (title: String, participants: [String], otherAttendees: Int?, facts: CalendarLookup.Info?) {
        guard MeetingMetadata.isPlaceholderTitle(title),
              // A calendar that hangs must not hold up a transcription.
              let calendar = await calendarMeetingInfo(at: startedAt) else {
            return (title, [], nil, nil)
        }
        return (calendar.title, calendar.participants, calendar.otherAttendees, calendar)
    }

    // MARK: - External commands (App Intents / URL scheme / global hotkey)

    /// Verbs that external entry points can dispatch. Raw values double as the
    /// `kleoth://<verb>` URL hosts.
    public enum Command: String, Sendable {
        case record
        case stop
        case toggle
        case summarizeLatest = "summarize-latest"
    }

    /// Single dispatch point shared by every external surface, so they all run
    /// the exact same code path. Every one of them — the global hotkey and
    /// `kleoth://` — starts with origin `shortcut`, as the intent does.
    public func handle(_ command: Command) {
        switch command {
        case .record:
            Task { await start(origin: .shortcut) }
        case .stop:
            Task { await stop() }
        case .toggle:
            Task { if isRecording { await stop() } else { await start(origin: .shortcut) } }
        case .summarizeLatest:
            Task {
                windowMessage = nil
                // A link has no dialog to answer in, as the intent does.
                guard let refusal = await summarizeLatest().refusal else { return }
                windowMessage = refusal
                MainWindow.shared.bringForward()
            }
        }
    }

    /// Summarizes the newest meeting in place (`kleoth://summarize-latest` and
    /// its intent), and only ever that one. A Stop → Summarize Latest Shortcut
    /// runs while the meeting it just stopped is still processing or
    /// untranscribed; falling back to an older meeting would re-summarize that
    /// one — a paid call that replaces its summary. A thin wrapper, so every
    /// summary retry runs the one code path in `summarize(_:)`.
    ///
    /// While recording, the newest meeting is the one being recorded (the list
    /// leaves it out until it stops): "The newest meeting isn't transcribed
    /// yet." Otherwise the list is reloaded first, so the choice never rests
    /// on a stale scan. No meeting at all: "No meeting to summarize yet." A
    /// newest meeting that is queued or running is left alone — `summarize(_:)`
    /// would refuse it anyway. One without a transcript (not `isProcessed`)
    /// gets "The newest meeting isn't transcribed yet.": nothing failed, so
    /// nothing is pinned on the meeting. Anything else is summarized. What the
    /// link couldn't do is said over the window's list (`handle(_:)`).
    ///
    /// Returns the outcome for the intent's dialog, as `stop()` does: the
    /// message set above, or `summarize(_:)`'s own status. A meeting still
    /// queued or running returns "The newest meeting is still being
    /// processed." and leaves the status line alone: it may be showing that
    /// run's progress, which the detail pane's banner echoes. The dialog can't
    /// just read the line — after a Stop it would often answer "Idle".
    @discardableResult
    public func summarizeLatestMeeting() async -> String { await summarizeLatest().outcome }

    /// `refusal`: the outcome too, when nothing was started and no meeting says so.
    private func summarizeLatest() async -> (outcome: String, refusal: String?) {
        func refused(_ message: String) -> (String, String?) {
            statusMessage = message
            return (message, message)
        }
        guard !isRecording else { return refused("The newest meeting isn't transcribed yet.") }
        loadRecentMeetings()
        guard let newest = recentMeetings.first else { return refused("No meeting to summarize yet.") }
        guard !isProcessingMeeting(newest.directory) else {
            let message = "The newest meeting is still being processed."
            return (message, message)
        }
        guard newest.isProcessed else { return refused("The newest meeting isn't transcribed yet.") }
        let refusal = await summarize(newest)
        return (statusMessage, refusal)
    }

    /// Summarizes one transcribed meeting in place with the current summary
    /// provider — the detail pane's Summarize button and summarize-latest.
    ///
    /// Runs outside the pipeline queue: it runs no WhisperKit, so it has no
    /// reason to wait behind a transcription. The transcript is left alone.
    /// Success saves `summary.json` / `summary.md` and adopts the model's title
    /// for a placeholder title; the previous failure card was already cleared
    /// by `markProcessing`. Any failure — a provider that can't be resolved
    /// included — leaves a summary already on disk and is kept in the
    /// meeting's `status.json` (`report`), unless no AI is set up, or another
    /// run owns the folder by then (it claimed it while the provider
    /// resolved): those are said in the popover only.
    ///
    /// `receiver`: who the page named beside the button; another AI by now
    /// gets nothing.
    ///
    /// Returns what kept it from starting when only the status line says it.
    @discardableResult
    public func summarize(_ meeting: RecentMeeting, receiver: SummaryReceiver? = nil) async -> String? {
        let dir = meeting.directory
        guard !isProcessingMeeting(dir) else { return nil }  // already queued or running
        guard !refusedUntilSettingsReadable(dir) else { return nil }

        let summarizer: Summarizer
        let selection: ProviderFactory.Selection
        do {
            (summarizer, selection) = try await AppConfig.makeSummarizer()
        } catch {
            // The user asked for THIS meeting's summary, so the refusal shows
            // on it — unless another run claimed the folder while the provider
            // resolved (the re-check below drops this attempt the same way).
            return report(noSummaryAI(error, asked: true), in: dir, busy: isProcessingMeeting(dir))
        }
        // Resolving the provider suspended, so the guard above is stale: re-check
        // before claiming the folder or two rapid triggers (`kleoth://summarize-latest`
        // twice, a Shortcut fired twice, a double-clicked Summarize) would both
        // summarize and both rewrite it. This guard and `markProcessing` run in
        // one main-actor turn, so nothing can slip between them.
        guard !isProcessingMeeting(dir) else { return nil }
        guard isStill(receiver, selection) else {
            await refreshProviderStatus()
            return report(.receiverChanged(selection.provider), in: dir, busy: isProcessingMeeting(dir))
        }
        markProcessing(dir, as: .summarizing)
        statusMessage = "Summarizing…"
        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
        do {
            let names = store.loadSpeakerMap(in: dir)
            let transcript = try store.loadTranscript(in: dir)
            var meta = loadMetadata(in: dir)
            meta.model = selection.model
            meta.summaryProvider = selection.provider.rawValue

            // Personal context (design 2026-12-06): nil with the switch off.
            let background = await AppConfig.personalContextBlock(meetingDir: dir, metadata: meta)
            var summarizer = summarizer
            // Near the token guard the block gives way (and `context.json` says so).
            let contextLeftOut = summarizer.carry(background: background?.text, transcript: transcript, metadata: meta)
                ? PersonalContextRecord.transcriptTooLong : nil
            let (summary, summaryUSD) = try await summarizer.summarize(transcript: transcript, metadata: meta)

            let previous = meta.cost ?? CostBreakdown()
            meta.cost = CostBreakdown(
                transcriptionUSD: previous.transcriptionUSD,
                summaryUSD: summaryUSD,
                audioDurationSecs: previous.audioDurationSecs
            )
            meta = try store.saveSummary(summary, transcript: transcript, askedWith: names, metadata: meta, in: dir).metadata
            PersonalContext.recordSummary(background, leftOut: contextLeftOut, metadata: meta, in: dir)
            contentRevision &+= 1
            CoverController.shared?.summaryWritten(in: dir)
            AfterMeetingController.shared?.summaryWritten(in: dir)
            statusMessage = "Summarized \"\(meta.title)\"."
        } catch {
            report(.summaryFailed(MeetingProblem.reason(for: error)), in: dir)
        }
        unmarkProcessing(dir)
        return nil
    }

    /// The most recent meeting's rendered transcript text, for `GetLatestTranscript`.
    public func latestTranscriptText() -> String? {
        guard let latest = recentMeetings.first else { return nil }
        let url = latest.directory.appendingPathComponent("transcript.md")
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Consent

    /// Records the user's acknowledgement that everyone consents to recording.
    ///
    /// While the settings can't be read it counts for this launch only — a
    /// meeting can always be recorded, after the "Before you record" notice —
    /// and is saved once they can be (`applyFirstRunFacts`). Nothing is
    /// written meanwhile.
    public func acknowledgeConsent() {
        consentAcknowledged = true
        guard Keychain.isAvailable else {
            consentGivenWhileUnreadable = true
            return
        }
        Keychain.set("true", Keychain.Account.consentAcknowledged)
    }

    // MARK: - Onboarding

    /// Persists the user's display name (trimmed) and updates in-memory state, so
    /// the next recording labels their own voice (`speaker_0`) with it. An empty
    /// name is stored as empty and falls back to "You" at speaker-map time.
    /// Refused (nothing changes) while the settings can't be read.
    public func updateUserName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.set(trimmed, Keychain.Account.userName) else { return }
        userName = trimmed
    }

    /// Marks first-run onboarding as finished, so the welcome window never
    /// auto-opens again. Idempotent — safe to call from both the explicit "Done"
    /// path and the window's `onDisappear` (closing mid-flow counts as done).
    /// Refused while the settings can't be read: the window then never saved
    /// anything, and the read that gets through decides afresh.
    public func completeOnboarding() {
        guard Keychain.set("true", Keychain.Account.onboardingCompleted) else { return }
        needsOnboarding = false
    }

    /// Requests microphone access, surfacing the system permission prompt the
    /// first time. Returns whether access was granted (already-granted resolves
    /// immediately as `true`).
    public func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// The current microphone authorization status, for reflecting permission
    /// state in the onboarding UI without triggering a prompt. `nonisolated` so a
    /// view can read it synchronously off the main actor.
    nonisolated public static func microphoneStatus() -> AVAuthorizationStatus {
        if let demoMicrophoneStatus { return demoMicrophoneStatus }
        return AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// Triggers the one-time System Audio Recording permission prompt by creating
    /// and immediately tearing down a throwaway process tap — the only
    /// App-Store-safe way to surface it (there is no query/request API). No-op on
    /// systems below macOS 14.4, where the audio tap is unavailable.
    public func primeSystemAudioPermission() {
        if #available(macOS 14.4, *) {
            SystemAudioTap.primePermission()
        }
    }

    // MARK: - Settings / credentials refresh

    /// Re-reads credentials and settings: the user's once the settings item
    /// was read, the withheld ones until then (`AppConfig`). Called by
    /// `settingsReloaded()` when the read gets through.
    public func refreshConfiguration() {
        credentials = AppConfig.credentials()
        settings = AppConfig.settings()
    }

    /// Whether an ElevenLabs key is configured — gates the SOTA "Fully transcribe".
    public var hasElevenLabsKey: Bool {
        !(credentials.elevenLabsKey ?? "").isEmpty
    }

    // Every `update…` below writes first and changes memory only when the
    // write went through: while the settings item can't be read, every write
    // is refused (`Keychain`), and the app keeps showing what is stored.

    /// Persists the ElevenLabs API key and updates the in-memory credentials.
    public func updateElevenLabsKey(_ key: String) {
        guard Keychain.set(key, Keychain.Account.elevenLabsKey) else { return }
        credentials.elevenLabsKey = key.isEmpty ? nil : key
        objectWillChange.send()     // an open meeting's cloud buttons follow the key
    }

    /// Persists the OpenRouter API key and updates the in-memory credentials.
    public func updateOpenRouterKey(_ key: String) {
        guard Keychain.set(key, Keychain.Account.openRouterKey) else { return }
        credentials.openRouterKey = key.isEmpty ? nil : key
        providerSettingsChanged()
    }

    /// Persists the default model and updates the in-memory settings.
    public func updateDefaultModel(_ model: String) {
        guard !model.isEmpty, Keychain.set(model, Keychain.Account.defaultModel) else { return }
        settings.defaultModel = model
    }

    /// Persists the AI provider pick ("auto" or an `AIProvider` raw value).
    ///
    /// Automatic is stored as the non-empty sentinel `"auto"` — NOT as an empty
    /// string, which `Keychain.set` treats as "clear this secret" and deletes.
    /// A deleted key is indistinguishable from never having been set, so the
    /// one-time OpenRouter seed in `AppConfig.mergeSettingsFromKeychain` would
    /// re-fire on the next settings read and flip the picker back off Automatic
    /// forever. `AIProvider.parse` already maps `"auto"` → nil on the way in.
    public func updateAIProvider(_ raw: String) {
        let pick = AIProvider.parse(raw)
        guard Keychain.set(pick?.rawValue ?? "auto", Keychain.Account.aiProvider) else { return }
        settings.providerSettings.pick = pick
        providerSettingsChanged()
    }

    /// Persists the local OpenAI-compatible server's API root (empty is
    /// the default; one that can't be used changes nothing, and Settings says so).
    public func updateLocalServerURL(_ raw: String) {
        guard let url = ProviderSettings.typedServerURL(raw), Keychain.set(url.absoluteString, Keychain.Account.localServerURL) else { return }
        settings.providerSettings.localServerURL = url
        providerSettingsChanged()
    }

    /// Persists the local server's optional bearer token.
    public func updateLocalServerKey(_ key: String) {
        guard Keychain.set(key, Keychain.Account.localServerKey) else { return }
        settings.providerSettings.localServerKey = key.isEmpty ? nil : key
        providerSettingsChanged()
    }

    /// Persists the model for `task` on `provider` (empty = the provider's default).
    ///
    /// Merged into the map the item holds NOW (`Keychain.update`), never a
    /// copy held in memory: one model changes, every other stays as stored.
    /// With nothing stored, the base is config.json's map, as before.
    public func updateProviderModel(_ model: String, for task: AIProvider.Task, on provider: AIProvider) {
        let nothingStored = AppConfig.fileSettings().providerSettings.models
        guard let merged = Keychain.update(Keychain.Account.aiModels, { stored in
            ProviderSettings.modelsJSON(stored: stored, nothingStored: nothingStored,
                                        settingModel: model, for: task, on: provider)
        }) else { return }
        settings.providerSettings.models = ProviderSettings.parseModels(merged)
        providerSettingsChanged()
    }

    /// Drops the detector's cache and re-resolves both tasks — every provider
    /// setting change goes through here.
    ///
    /// Debounced by cancelling the previous pass: `SettingsView.commitAll()`
    /// writes four keys in a row on close, and four concurrent probe passes
    /// would race to publish. A cancelled pass reports false negatives (the
    /// process runner kills its child, the transport throws `.cancelled`), so
    /// its result is dropped before it can be shown — `ProviderDetector`
    /// likewise refuses to cache a snapshot taken under cancellation.
    private func providerSettingsChanged() {
        guard !DemoMode.isOn else { return }    // `refreshProviderStatus`'s rule
        providerRefreshTask?.cancel()
        providerRefreshTask = Task {
            await AppConfig.detector.refresh()
            let status = await AppConfig.providerStatus()
            guard !Task.isCancelled, status != providerStatus else { return }
            providerStatus = status
        }
    }

    /// Persists the preferred on-device transcription language and updates the
    /// in-memory settings. Empty / `"auto"` means automatic detection (stored as
    /// an empty value and surfaced as `nil` to the engine).
    public func updateTranscriptionLanguage(_ code: String) {
        let normalized = Self.normalizedTranscriptionLanguage(code)
        guard Keychain.set(normalized ?? "", Keychain.Account.transcriptionLanguage) else { return }
        settings.transcriptionLanguage = normalized
    }

    /// Persists whether a finished recording is transcribed automatically and
    /// updates the in-memory settings. Off by default: stopped recordings wait
    /// as "Untranscribed" until the user picks an engine.
    public func updateAutoTranscribe(_ enabled: Bool) {
        guard Keychain.set(enabled ? "true" : "false", Keychain.Account.autoTranscribe) else { return }
        settings.autoTranscribe = enabled
    }

    /// Persists the personal-context switch (design 2026-12-06; strict "true"
    /// opt-in, "false" stored when turned off so config.json can't turn it
    /// back on). Turning it on creates `context/me.md` from its template once
    /// (never overwritten, never on a demo launch).
    public func updatePersonalContext(_ enabled: Bool) {
        guard !DemoMode.isOn,
              Keychain.set(enabled ? "true" : "false", Keychain.Account.personalContext) else { return }
        settings.personalContext = enabled
        if enabled { _ = try? PersonalContextFiles(outputDir: settings.outputDir).createProfileIfMissing() }
    }

    // Meeting covers. None of these calls `providerSettingsChanged()`: the
    // scene step rides on the summary provider, and no cover setting changes
    // how that resolves. Each ends with `CoverController.settingsChanged()`,
    // so the cover surfaces follow the stored value.

    /// Persists the cover engine (nil = Off). Off is stored as the non-empty
    /// sentinel `"off"` — an empty Keychain write deletes the key, and a
    /// deleted key would let a `config.json` engine back in (the
    /// `updateAIProvider` lesson).
    public func updateCoverEngine(_ engine: CoverEngine?) {
        var next = settings.coverSettings
        next.engine = engine
        guard Keychain.set(next.engineStorageValue, Keychain.Account.coverEngine) else { return }
        settings.coverSettings.engine = engine
        // Off cancels every queued and running cover (§3.2) BEFORE the views
        // learn it is Off, so none of them shows Off while a job still runs.
        if engine == nil { CoverController.shared?.cancelAll() }
        CoverController.shared?.settingsChanged()
    }

    /// Persists whether a cover is drawn right after each summary is saved.
    public func updateCoverAutomatic(_ enabled: Bool) {
        guard Keychain.set(enabled ? "true" : "false", Keychain.Account.coverAutomatic) else { return }
        settings.coverSettings.automatic = enabled
        CoverController.shared?.settingsChanged()
    }

    /// Persists the look of new covers (nil = Random, stored as `"random"`).
    public func updateCoverStyle(_ style: CoverStyle?) {
        var next = settings.coverSettings
        next.style = style
        guard Keychain.set(next.styleStorageValue, Keychain.Account.coverStyle) else { return }
        settings.coverSettings.style = style
        CoverController.shared?.settingsChanged()
    }

    /// Persists the image model for `engine` (empty = the engine's default),
    /// merged into the map the item holds now (`updateProviderModel`'s rule).
    public func updateCoverModel(_ model: String, for engine: CoverEngine) {
        let nothingStored = AppConfig.fileSettings().coverSettings.models
        // "{}" when empty: a non-empty write keeps the key.
        guard let merged = Keychain.update(Keychain.Account.coverModels, { stored in
            CoverSettings.modelsJSON(stored: stored, nothingStored: nothingStored,
                                     settingModel: model, for: engine)
        }) else { return }
        settings.coverSettings.models = CoverSettings.parseModels(merged)
        CoverController.shared?.settingsChanged()
    }

    /// Normalizes a stored/selected language value into a Whisper code or `nil`
    /// (automatic): trims, lowercases, and maps empty / `"auto"` to `nil`.
    static func normalizedTranscriptionLanguage(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespaces).lowercased(),
              !trimmed.isEmpty, trimmed != "auto" else { return nil }
        return trimmed
    }

    /// Persists the output directory and updates the in-memory settings.
    public func updateOutputDir(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        guard Keychain.set(url.path, Keychain.Account.outputDir) else { return }
        settings.outputDir = url
        AppConfig.rememberOutputDir(url)
        loadRecentMeetings()
        // The screen-recordings folder lives under the output dir, so the
        // Recordings list is now looking at the wrong place
        // (`DictationController.syncLogStore` makes the same promise).
        ScreenRecordingController.shared?.reloadRecordings()
        startWatchingOutputDir()
    }

    // MARK: - Recording lifecycle

    /// Begins a new recording session.
    ///
    /// Guards on consent and platform availability, then starts the capture
    /// `Recorder`, writing audio into a fresh per-session directory under the
    /// configured output directory. Errors are surfaced into `statusMessage`
    /// rather than thrown, so the UI never crashes.
    ///
    /// The consent guard lives here and nowhere else. A refusal also bumps
    /// `consentRequest`, which brings up the "Before you record" window, so
    /// every start path — the hotkey, `kleoth://`, the intent, and any new one
    /// — gets a visible refusal without checking consent itself.
    ///
    /// Returns what happened (`MeetingStartOutcome`) for the pill's bridge;
    /// every older caller ignores it and reads the published state instead.
    /// `origin` says which surface started it — the popover and onboarding
    /// `.menu` (the default), the hotkey / `kleoth://` / the intent
    /// `.shortcut`, the bridge `.pill` / `.offer`, the "Before you record"
    /// window the refused start's (`consentWindowOrigin`) — and `stop()`
    /// writes it into the meeting's context. `event`: the calendar event an
    /// Up next row's Record started it for (`.calendar`), pinned in `stop()`'s
    /// lookup; nil for every other start.
    @discardableResult
    public func start(origin: MeetingStartOrigin = .menu, event: CalendarEventKey? = nil) async -> MeetingStartOutcome {
        // No `await` until `isRecording = true`: the consent window's double-click safety needs it.
        guard !isRecording else { return .alreadyRecording }
        startFailure = nil

        guard consentAcknowledged else {
            statusMessage = "Acknowledge the recording consent notice first."
            // The window this brings up starts on the asker's behalf.
            consentRefusedOrigin = origin
            consentRefusedEvent = event
            consentRequest &+= 1
            return .needsConsent
        }

        guard #available(macOS 14.4, *) else {
            statusMessage = "Recording requires macOS 14.4 or later."
            startFailure = statusMessage
            return .failed(statusMessage)
        }

        var marker: UnfinishedMeetingMarker?
        do {
            let dir = try makeSessionDirectory()
            // The folder is unfinished until its stop has finished; the lock
            // tells the launch pass (of any process) it is being recorded.
            marker = UnfinishedMeetingMarker.begin(in: dir)
            let recorder = Recorder()
            let current = AppConfig.settings()
            recorder.inputDeviceId = current.inputDeviceId
            // "Check that": the in-memory tail of both lanes, only with the
            // feature on (live-check design §3.2). Freed by the recorder's stop.
            recorder.liveTailSeconds = current.liveCheck.enabled ? current.liveCheck.tailSeconds : nil
            try recorder.start(outputDir: dir)
            // Its folder is the withheld settings' (maybe not the user's):
            // brought home once they are read.
            if !Keychain.isAvailable { Self.noteRecordedWhileUnreadable(dir) }
            let since = Date()
            recorderBox = recorder
            activeRecordingDir = dir
            activeCaptureMarker = marker
            activeRecordingStartedAt = since
            activeRecordingOrigin = origin
            activeRecordingEvent = event
            consentRefusedOrigin = nil
            consentRefusedEvent = nil
            recordingSince = since
            isRecording = true
            statusMessage = "Recording…"
            notifyCapture(.started(since: since, directory: dir))
            return .started(since: since)
        } catch {
            // Nothing was recorded (a failed start leaves no lane): no marker either.
            marker?.finish()
            recorderBox = nil
            activeRecordingDir = nil
            activeRecordingStartedAt = nil
            recordingSince = nil
            isRecording = false
            let reason = MeetingProblem.reason(for: error)
            statusMessage = "Could not start recording: \(reason)"
            startFailure = statusMessage
            return .failed(reason)
        }
    }

    /// Stops the current session, surfaces the meeting in the recent list right
    /// away (as a spinner row), writes its `meta.json` (name, participants,
    /// context) once the audio is final, and queues transcription/summarization
    /// in the background — the record button is free for the next meeting
    /// immediately.
    ///
    /// Returns a short user-facing description of the outcome (used as the
    /// Shortcuts dialog); the popover reads live state instead.
    @discardableResult
    public func stop() async -> String {
        guard isRecording, #available(macOS 14.4, *) else {
            isRecording = false
            return "Nothing is recording."
        }

        guard let ending = endActiveRecording(), let recorder = ending.recorder as? Recorder else {
            statusMessage = "No active recording to stop."
            notifyCapture(.stopFailed(message: statusMessage, directory: nil))
            return statusMessage
        }
        let dir = ending.dir
        let startedAt = ending.startedAt
        let stoppedAt = ending.stoppedAt
        var context = ending.context
        let pinnedEvent = ending.pinnedEvent
        let marker = ending.marker
        // A quit from here to the end of the stop waits for it (`beginTerminationStop`).
        let stopKey = dir.standardizedFileURL.path
        stopsInFlight[stopKey] = StopInFlight(dir: dir, startedAt: startedAt, context: context)
        isSavingMeeting = true
        defer { stopEnded(stopKey) }

        // Mark the folder as processing *before* the scan: that's what flips
        // `loadRecentMeetings` from hiding it (active recording) to listing it
        // as an in-flight row with a spinner.
        statusMessage = "Finalizing recording…"
        markProcessing(dir, as: .saving)
        notifyCapture(.finalizing(directory: dir))

        // Finalize capture entirely off the main actor: both stopping the audio
        // devices and — far heavier — decoding both sources and re-encoding the
        // single 2-channel file is seconds of work for a long meeting, and running
        // it synchronously on the main actor was the ~30s freeze on stop. The
        // recorder is used only here after capture ends (nothing else touches it:
        // `start()` builds a fresh `Recorder` per session) and this method's only
        // reference is moved into the task, so the `nonisolated(unsafe)` capture
        // is race-free.
        let audioFileURL: URL
        // Nothing of the microphone was recorded; or some of it may be missing.
        let microphoneLost: Bool
        let microphoneDoubtful: Bool
        // Lanes whose finish failed twice: their audio is kept in the
        // in-flight file, and the next launch finishes them.
        var unfinishedLanes: [String] = []
        // Lanes that can never be read: kept under the damaged name, and the
        // meeting goes on with the other side (lane → that name).
        var unusableLanes: [String: String] = [:]
        do {
            let twoChannel = dir.appendingPathComponent("meeting.m4a")
            let mic = dir.appendingPathComponent(Recorder.micFileName)
            let system = dir.appendingPathComponent(Recorder.systemFileName)
            nonisolated(unsafe) let capture = recorder
            let laneOutcomes: [String: CaptureLaneFile.Outcome]
            (audioFileURL, microphoneLost, microphoneDoubtful, laneOutcomes) = try await Task.detached(priority: .userInitiated) {
                // Stops both captures and finishes each lane's ADTS file into
                // its `.m4a` (`CaptureLaneFile`: a packet copy).
                try capture.stop()
                // The combine takes whichever channel holds audio, so a dead
                // microphone lane still leaves a playable, transcribable file.
                let combined = try? Recorder.combineChannels(
                    micURL: mic, systemURL: system, outputURL: twoChannel
                )
                // A microphone lane that is only not finished yet is not lost,
                // and one that cannot be read says so in its own words.
                let micUnfinished: Bool
                switch capture.laneOutcomes[Recorder.micFileName] {
                case .unreadable, .unusable: micUnfinished = true
                default: micUnfinished = false
                }
                // One failed write says only that some of it may be missing.
                let lost = !micUnfinished && UnfinishedMeetingRecovery.microphoneLost(in: dir)
                let doubtful = !micUnfinished && !lost && (capture.micWriteFailed || !Recorder.holdsAudio(mic))
                return (combined ?? (Recorder.holdsAudio(mic) ? mic : system), lost, doubtful, capture.laneOutcomes)
            }.value
            for (lane, outcome) in laneOutcomes.sorted(by: { $0.key < $1.key }) {
                switch outcome {
                case .unreadable(let reason):
                    // Its in-flight file stays: the next launch finishes it.
                    log.error("\(lane, privacy: .public) not finished: \(reason, privacy: .public)")
                    unfinishedLanes.append(lane)
                case .finishedWithLoss(_, let frames, let skipped, let keptAs):
                    log.error("\(lane, privacy: .public) finished with \(skipped, privacy: .public) damaged bytes skipped (\(frames, privacy: .public) frames kept); the source is kept as \(keptAs, privacy: .public)")
                case .unusable(let reason, let keptAs):
                    log.error("\(lane, privacy: .public) cannot be read: \(reason, privacy: .public); kept as \(keptAs, privacy: .public), the meeting goes on without it")
                    unusableLanes[lane] = keptAs
                case .finished, .empty, .missing:
                    break
                }
            }
        } catch {
            let reason = MeetingProblem.reason(for: error)
            report(.stopFailed(reason), in: dir)
            // The stop did not finish: the marker stays for the next launch.
            marker?.release()
            // Resurfaces the saved audio as an "Untranscribed" row.
            unmarkProcessing(dir)
            notifyCapture(.stopFailed(message: reason, directory: dir))
            return statusMessage
        }

        // A meeting with no microphone track must say so: the capture used to
        // fail in silence (a three-channel microphone array, 2026-11-16) and
        // the first sign was a transcription that never worked. It stays on
        // the meeting (`status.json`, below); the other side is saved and
        // transcribes.
        if microphoneLost {
            log.error("microphone lane lost: write failed or empty mic.m4a")
            statusMessage = "Your microphone was not recorded in this meeting. The other side was saved and can be transcribed."
        } else if microphoneDoubtful {
            log.error("microphone lane: a write failed or it holds no sound")
            statusMessage = Self.microphonePartlyLostMessage
            microphonePartlyLost.insert(stopKey)
        }
        // A lane the stop could not finish is NOT lost: its audio is in its
        // in-flight file, and the next launch finishes it, combines the
        // meeting again and (auto-transcribe on) transcribes it then. Not
        // now: a transcript of half the meeting would be made twice.
        let finishedLater = !unfinishedLanes.isEmpty
        // A side that can never be read: said on the meeting for good (it
        // outlives the transcription's fresh start, `laneNotes`).
        if let note = Self.unusableLanesMessage(unusableLanes) {
            laneNotes[dir.standardizedFileURL.path] = note
            statusMessage = note
        }
        if finishedLater {
            report(.passing(Self.audioFinishedLaterMessage), in: dir)
        }

        // Every meeting gets its meta.json now — title, date, participants,
        // consent and where it happened — auto-transcribe on or off, so the
        // row is named and renameable before transcription and the context
        // survives until then (§3.2.6, §4.5). Never earlier: a folder listed
        // mid-recording would cache a partial duration (`durationCache`). The
        // list keys "processed" on `transcript.json`, so this row stays
        // Untranscribed. One calendar lookup, off the main actor, names the
        // meeting and fills the context's calendar fields — the event's facts
        // (personal-context design §2.1): local keys and what a summary with
        // personal context may quote. An Up next start pins its event while it
        // is near the recording.
        let calendar = await calendarMeetingInfo(
            ending.calendar, at: startedAt, service: context.service, pinned: pinnedEvent, recordingEnd: stoppedAt
        )
        if let calendar { context.fill(from: calendar) }
        let title = calendar?.title ?? MeetingNaming.placeholderTitle(service: context.service, startedAt: startedAt)
        let participants = calendar?.participants ?? []
        writeMetadata(
            MeetingMetadata(
                title: title,
                date: Self.dayString(startedAt),
                startedAt: Self.isoDateTime(startedAt),
                participants: participants,
                consentAcknowledged: consentAcknowledged,
                context: context
            ),
            in: dir
        )
        if microphoneLost { recordMissingMicrophone(in: dir) }

        // Saved. No `await` from here to the guard below, so `transcribing` is
        // the same `auto_transcribe` the guard reads.
        // A meeting started while the settings could not be read is handed
        // on by `bringHomeMeetingsRecordedWhileUnreadable`, once it is in the
        // user's meetings folder (the read may have landed while it recorded).
        let recordedWhileUnreadable = Self.recordedWhileUnreadable.contains(stopKey)
        let handsOffNow = settings.autoTranscribe && !finishedLater && !isTerminating && !recordedWhileUnreadable
        notifyCapture(.saved(
            directory: dir,
            seconds: stoppedAt.timeIntervalSince(startedAt),
            transcribing: handsOffNow
        ))
        // The stop is done (the hand-off below runs in this same turn): the
        // folder is a finished meeting, its marker goes. Kept (its lock let
        // go) when a lane is left for the next launch or the app is quitting:
        // the next launch then finishes the folder and hands it on, once.
        if finishedLater || isTerminating {
            marker?.release()
        } else {
            marker?.finish()
        }

        // Auto-transcribe is opt-in: with it off, the audio (including the
        // combined meeting.m4a built above, needed for playback) and the
        // meta.json above are saved and the row lists as "Untranscribed" until
        // the user picks an engine (`transcribeOnDevice` → `runPipeline`, which
        // reads this meta.json back).
        guard handsOffNow else {
            unmarkProcessing(dir)
            // Settings that can't be read withhold auto-transcribe (as off):
            // the meeting waits for the read, which brings it home and
            // transcribes it if the user's setting is on. Read while it
            // recorded: now, on a later turn (after this stop has ended).
            if recordedWhileUnreadable, Keychain.isAvailable, !isTerminating {
                Task { [weak self] in self?.bringHomeMeetingsRecordedWhileUnreadable() }
            }
            // Only claim the status line if a newer recording doesn't own it.
            if statusMessage == "Finalizing recording…" {
                statusMessage = finishedLater ? Self.audioFinishedLaterMessage : "Recording saved."
            }
            return finishedLater ? Self.audioFinishedLaterMessage : "Recording saved."
        }

        // Hand off to the serial pipeline queue. From here the in-list spinner
        // row is the progress surface, so clear the transient status — unless a
        // newer recording already owns it.
        if statusMessage == "Finalizing recording…" { statusMessage = "Idle" }
        setWork(.waiting, on: dir)
        enqueuePipelineJob(for: dir) { [weak self] in
            // One meeting = one folder: the transcript saves into the SAME
            // folder the audio was captured into.
            await self?.runPipeline(
                audioFile: audioFileURL,
                title: title,
                meetingDir: dir,
                startedAt: startedAt,
                participants: participants,
                otherAttendees: calendar?.otherAttendees
            )
        }
        return "Recording saved — transcribing in the background."
    }

    /// What every stop takes from the active recording before its first
    /// `await` (`stop()` and the quit's `beginTerminationStop`).
    private struct EndingRecording {
        /// The `Recorder` (type-erased like `recorderBox`).
        let recorder: AnyObject
        let dir: URL
        let startedAt: Date
        let stoppedAt: Date
        var context: MeetingContext
        let pinnedEvent: CalendarEventKey?
        /// What was read during the call; nil: nothing, or not yet.
        let calendar: CalendarEvents?
        let marker: UnfinishedMeetingMarker?
    }

    /// The synchronous first half of a stop: `isRecording` false, the
    /// meeting's context read, the capture slot freed. Nil (and the slot
    /// cleared) when no recorder or folder is there to stop.
    private func endActiveRecording() -> EndingRecording? {
        isRecording = false
        // The meeting's length ends here, not after the seconds of finalize below.
        let stoppedAt = Date()
        let startedAt = activeRecordingStartedAt ?? stoppedAt
        // Where the meeting happened, read NOW: before `recordingSince` goes
        // nil and before the first `await`. The detection controller hears
        // that change at the caller's first suspension, and its detector then
        // forgets the meeting's linked source — read after the finalize, a
        // call that held the mic < 20 s would get no app or service at all
        // (pre-flight I-10). The origin is this controller's own.
        var context = meetingContextProvider?(startedAt, stoppedAt) ?? MeetingContext()
        context.startedFrom = activeRecordingOrigin.rawValue
        let pinnedEvent = activeRecordingEvent
        activeRecordingEvent = nil
        let calendar = activeRecordingDir.flatMap { liveCalendar.finished(LiveCall.id($0)) }
        if let dir = activeRecordingDir { liveCalendar.ended(LiveCall.id(dir)) }
        let marker = activeCaptureMarker
        activeCaptureMarker = nil

        guard let recorder = recorderBox, let dir = activeRecordingDir else {
            marker?.release()
            recorderBox = nil
            activeRecordingDir = nil
            recordingSince = nil
            return nil
        }

        // Capture everything this meeting needs (above), then free the capture
        // slot immediately so the next recording can start while this one
        // finalizes and transcribes in the background.
        recorderBox = nil
        activeRecordingDir = nil
        activeRecordingStartedAt = nil
        recordingSince = nil
        return EndingRecording(
            recorder: recorder, dir: dir, startedAt: startedAt, stoppedAt: stoppedAt,
            context: context, pinnedEvent: pinnedEvent, calendar: calendar, marker: marker
        )
    }

    // MARK: - Quit

    /// Quit while a meeting records or is still being saved
    /// (`applicationShouldTerminate`: ⌘Q, the popover's Quit, logout,
    /// restart, shut down, an Apple-Event quit; NOT a `kill`, a crash or a
    /// power cut — the launch pass covers those). Returns false at once when
    /// neither is the case; otherwise calls `completion` on a LATER
    /// main-queue turn once the meeting's audio is finished and every stop
    /// in flight has ended, or after `quitBudgetSeconds`, whichever comes
    /// first.
    ///
    /// Synchronous before it returns, on purpose (a `Task` hop may never run
    /// once the app is on its way out): every stop still in flight
    /// (`stopsInFlight`: the user stopped the meeting a moment before) gets
    /// its `meta.json` now, with the context its stop read, and is waited
    /// for; such a stop then keeps its marker and queues nothing
    /// (`isTerminating`), so the next launch finishes what it could not and
    /// hands it on. The meeting recording now: its context is read, both
    /// captures are stopped and their files closed — every frame is on disk —
    /// and `meta.json` is written with the context and a placeholder title.
    /// Then, within the budget and side by side: the calendar look-up (a
    /// found event renames it and fills the context, as at a normal stop),
    /// and off the main actor each lane finished into its `.m4a` and
    /// `meeting.m4a` combined beside its final name and renamed (never
    /// half-written). Nothing is transcribed, summarized or acted on. If
    /// stopping the capture raised, the lanes are NOT finished (an audio
    /// thread may still write them): the next launch does it.
    ///
    /// The `.recording` marker is left on purpose: whatever the budget did not
    /// cover (a combine runs about 90× real time) the next launch finishes,
    /// and with auto-transcribe on it then transcribes the meeting, as the
    /// stop would have (`recoverUnfinishedMeetings`). With it off the meeting
    /// lists as Untranscribed.
    func beginTerminationStop(completion: @escaping @MainActor () -> Void) -> Bool {
        guard #available(macOS 14.4, *) else { return false }
        guard isRecording || !stopsInFlight.isEmpty else { return false }
        isTerminating = true
        terminationCompletion = completion
        terminationOwnStopDone = true

        // Stops already under way: the meeting's record now, before any
        // wait (the stop's own, with its calendar look-up, replaces it if it
        // gets that far).
        for stop in stopsInFlight.values.sorted(by: { $0.dir.path < $1.dir.path }) {
            writeMetadata(placeholderMetadata(startedAt: stop.startedAt, context: stop.context), in: stop.dir)
            log.notice("quit while saving \(stop.dir.lastPathComponent, privacy: .public): meta.json written; waiting for its stop")
        }

        terminationTimeout?.cancel()
        // `.terminateLater` from the caller on: the run loop keeps spinning,
        // so this sleep fires (the screen recording's quit relies on the same).
        terminationTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.quitBudgetSeconds))
            guard !Task.isCancelled else { return }
            self?.log.error("quit: the meeting's audio was not finished in \(Self.quitBudgetSeconds, privacy: .public) s; the next launch finishes it")
            self?.finishTerminationStop()
        }

        if isRecording {
            if let ending = endActiveRecording(), let recorder = ending.recorder as? Recorder {
                terminationOwnStopDone = false
                stopForTermination(ending, recorder: recorder)
            } else {
                notifyCapture(.stopFailed(message: "No active recording to stop.", directory: nil))
            }
        }
        terminationProgressed()
        return true
    }

    /// The quit's stop of the meeting recording when it came
    /// (`beginTerminationStop`).
    @available(macOS 14.4, *)
    private func stopForTermination(_ ending: EndingRecording, recorder: Recorder) {
        let dir = ending.dir
        terminationMarker = ending.marker
        // Both lanes closed NOW, before anything can fail to get its turn:
        // the engine and the tap stopped, their files closed and flushed (the
        // teardown of every stop, here on the main thread, where AppKit would
        // swallow an NSException and the concurrency runtime crash on it later).
        var frames: Recorder.LaneFrames?
        var captureStopped = true
        do {
            try catchingObjCExceptions { frames = recorder.stopCapture() }
        } catch {
            captureStopped = false
            log.error("quit: stopping the capture raised: \(error.localizedDescription, privacy: .public); the lanes are left for the next launch")
        }
        // The stop's own record of the meeting, with the context only this
        // process knows, before any wait: the next launch never writes over it.
        writeMetadata(placeholderMetadata(startedAt: ending.startedAt, context: ending.context), in: dir)
        // The pill's bar and "Check that" let go of the meeting, as at a stop.
        notifyCapture(.finalizing(directory: dir))
        log.notice("quit while recording \(dir.lastPathComponent, privacy: .public): lanes closed, meta.json written")

        let laneFrames = frames
        Task { @MainActor [weak self] in
            // A capture whose stop raised may still be writing its lanes:
            // they are not touched (the launch pass finishes them).
            let audio: Task<Bool, Never>? = captureStopped ? Task.detached(priority: .userInitiated) { () -> Bool in
                let outcomes = Recorder.finishLaneFiles(in: dir, frames: laneFrames)
                let finished = !outcomes.values.contains { if case .unreadable = $0 { return true } else { return false } }
                guard !Task.isCancelled else { return false }
                let combined = (try? MeetingAudioRepair.writeCombinedFile(in: dir)) != nil
                return finished && combined
            } : nil
            if let self {
                let calendar = await self.calendarMeetingInfo(
                    ending.calendar, at: ending.startedAt, service: ending.context.service,
                    pinned: ending.pinnedEvent, recordingEnd: ending.stoppedAt
                )
                if let calendar {
                    var context = ending.context
                    context.fill(from: calendar)
                    self.writeMetadata(
                        MeetingMetadata(
                            title: calendar.title,
                            date: Self.dayString(ending.startedAt),
                            startedAt: Self.isoDateTime(ending.startedAt),
                            participants: calendar.participants,
                            consentAcknowledged: self.consentAcknowledged,
                            context: context
                        ),
                        in: dir
                    )
                }
            }
            let complete = await audio?.value ?? false
            self?.log.notice("quit: the meeting's audio \(complete ? "finished" : "left for the next launch", privacy: .public)")
            self?.terminationOwnStopDone = true
            self?.terminationProgressed()
        }
    }

    /// The record a quit writes before any wait: the context the stop read,
    /// a placeholder title (the calendar look-up may rename it).
    private func placeholderMetadata(startedAt: Date, context: MeetingContext) -> MeetingMetadata {
        MeetingMetadata(
            title: MeetingNaming.placeholderTitle(service: context.service, startedAt: startedAt),
            date: Self.dayString(startedAt),
            startedAt: Self.isoDateTime(startedAt),
            participants: [],
            consentAcknowledged: consentAcknowledged,
            context: context
        )
    }

    /// A stop in `stopsInFlight` has ended (saved, failed, or left for the
    /// next launch).
    private func stopEnded(_ key: String) {
        stopsInFlight.removeValue(forKey: key)
        isSavingMeeting = !stopsInFlight.isEmpty
        terminationProgressed()
    }

    /// Replies to a quit once its own meeting and every stop in flight are done.
    private func terminationProgressed() {
        guard terminationCompletion != nil, terminationOwnStopDone, stopsInFlight.isEmpty else { return }
        finishTerminationStop()
    }

    /// Replies to the quit once, on a later main-queue turn (never before
    /// `applicationShouldTerminate` has returned `.terminateLater`). The
    /// marker's lock goes with the process.
    private func finishTerminationStop() {
        terminationTimeout?.cancel()
        terminationTimeout = nil
        guard let completion = terminationCompletion else { return }
        terminationCompletion = nil
        DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
    }

    /// The meeting's message when a lane could not be finished at its stop
    /// (its audio kept in the in-flight file for the next launch).
    static let audioFinishedLaterMessage =
        "Part of this meeting's audio could not be finished. It is kept and will be finished the next time Kleoth opens."

    /// The meeting's note, until Kleoth quits, when a write of the microphone
    /// failed but not all of it is known to be lost.
    private static let microphonePartlyLostMessage = "Some of your microphone's sound may be missing."

    /// Transcribes (and optionally summarizes) an existing audio file the user
    /// selected, reusing the same background pipeline as live recordings.
    public func transcribeExistingFile(_ url: URL) async {
        // No folder yet: the refusal shows in the popover only.
        guard !refusedUntilSettingsReadable(nil) else { return }
        let title = url.deletingPathExtension().lastPathComponent
        // Create the meeting folder up front (the pipeline would otherwise derive
        // one mid-run) so the import is marked + queued like any recording. The
        // folder holds no audio until the pipeline saves, so it stays out of the
        // list while working; the transient status line carries progress instead.
        let dir = try? makeSessionDirectory()
        if let dir { markProcessing(dir, as: .waiting) }
        let resolvedTitle = title.isEmpty ? defaultMeetingTitle() : title
        enqueuePipelineJob(for: dir) { [weak self] in
            await self?.runPipeline(
                audioFile: url,
                title: resolvedTitle,
                meetingDir: dir,
                startedAt: Date()
            )
        }
    }

    // MARK: - Speaker renaming

    /// Applies a `SpeakerMap` to the transcript stored in `meetingDir`, then
    /// re-renders and re-saves the meeting artifacts in place.
    public func rename(meetingDir: URL, map: SpeakerMap) {
        // A Summarize or pipeline run on this folder rewrites the same files.
        guard !isProcessingMeeting(meetingDir) else {
            let title = loadMetadata(in: meetingDir).title
            let work = meetingWork[meetingDir.standardizedFileURL.path] == .summarizing ? "summarizing" : "transcribing"
            windowMessage = "\"\(title)\" is still \(work) — rename its speakers when it finishes."
            return
        }
        do {
            let store = MeetingStore(baseDir: meetingDir.deletingLastPathComponent())
            let transcript = try store.loadTranscript(in: meetingDir)
            let summary = try store.loadSummary(in: meetingDir)
            let metadata = loadMetadata(in: meetingDir)

            let renamed = SpeakerMapper.apply(map, to: transcript)
            // The summary stores display *names* (action-item owners, highlight
            // speakers), so it must follow the rename too — `transcript` still
            // carries the previous names here, which is exactly the old→new link
            // the remap needs. Without this, summary.json kept the old names
            // forever and the detail view showed them on every reload.
            let renamedSummary = summary.map {
                SpeakerMapper.apply(map, toSummary: $0, previousTranscript: transcript)
            }
            let markdown = MarkdownRenderer.render(
                summary: renamedSummary,
                transcript: renamed,
                metadata: metadata,
                includeTranscript: true
            )

            // Reuse the meeting's existing directory, saving in place. No
            // summary.md for a transcript-only meeting: other readers (Raycast)
            // take its existence to mean the meeting has a summary.
            try store.save(
                in: meetingDir,
                raw: nil,
                transcript: renamed,
                summary: renamedSummary,
                summaryMarkdown: renamedSummary == nil ? nil : markdown,
                speakerMap: map,
                metadata: metadata,
                summaryIsNew: false
            )
            loadRecentMeetings()
            contentRevision &+= 1
            statusMessage = "Updated speaker names."
            windowMessage = nil
        } catch {
            windowMessage = "Could not rename speakers: \(error.localizedDescription)"
        }
    }

    /// Moves a meeting folder to the Trash and refreshes the list.
    @discardableResult
    public func deleteMeeting(_ meeting: RecentMeeting) -> Bool {
        deleteMeetings([meeting]) == 1
    }

    /// Moves several meeting folders to the Trash (recoverable in Finder),
    /// skipping any that are recording or mid-pipeline, and reloads the list
    /// once. Returns how many were actually trashed. Per the HIG, a recoverable
    /// Trash move needs no confirmation dialog — Finder doesn't ask either.
    @discardableResult
    public func deleteMeetings(_ meetings: [RecentMeeting]) -> Int {
        var trashedTitles: [String] = []
        var busyTitles: [String] = []
        var failure: String?

        for meeting in meetings {
            let dir = meeting.directory
            // Never pull a folder out from under the recorder or the pipeline.
            let isActiveRecording = activeRecordingDir.map {
                $0.standardizedFileURL == dir.standardizedFileURL
            } ?? false
            if isProcessingMeeting(dir) || isActiveRecording {
                busyTitles.append(meeting.title)
                continue
            }
            do {
                try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
                invalidateFolderSize(dir)
                let key = dir.standardizedFileURL.path
                meetingErrors.removeValue(forKey: key)
                for set in Self.noteSets { self[keyPath: set].remove(key) }
                CoverController.shared?.forget(dir)
                MeetingFinder.shared.forget(dir) // its words in the search cache go with it
                trashedTitles.append(meeting.title)
            } catch {
                failure = error.localizedDescription
            }
        }

        if !trashedTitles.isEmpty { loadRecentMeetings() }

        windowMessage = nil
        if let failure {
            windowMessage = "Could not delete: \(failure)"
        } else if !busyTitles.isEmpty {
            windowMessage = busyTitles.count == 1
                ? "Skipped \"\(busyTitles[0])\" — still transcribing."
                : "Skipped \(busyTitles.count) meetings — still transcribing."
        } else if trashedTitles.count == 1 {
            statusMessage = "Moved \"\(trashedTitles[0])\" to Trash."
        } else if trashedTitles.count > 1 {
            statusMessage = "Moved \(trashedTitles.count) meetings to Trash."
        }
        return trashedTitles.count
    }

    /// Reverts meetings to "Untranscribed": the transcript/summary artifacts and
    /// any archived variants move to the Trash (recoverable, so no confirmation —
    /// same HIG rationale as row deletes) while the audio, `speakers.json`, and
    /// `meta.json` identity (title/date/participants) stay, ready for a fresh
    /// transcription. Skips anything recording or mid-pipeline and reloads the
    /// list once. Returns how many were actually reverted. Re-transcribing later
    /// via `transcribeOnDevice` rebuilds the metadata from this kept `meta.json`:
    /// title, participants and context survive; consent is re-stamped.
    @discardableResult
    public func removeTranscriptions(_ meetings: [RecentMeeting]) -> Int {
        var revertedTitles: [String] = []
        var busyTitles: [String] = []
        var failure: String?

        for meeting in meetings {
            let dir = meeting.directory
            // Never rip artifacts out from under the recorder or the pipeline.
            let isActiveRecording = activeRecordingDir.map {
                $0.standardizedFileURL == dir.standardizedFileURL
            } ?? false
            if isProcessingMeeting(dir) || isActiveRecording {
                busyTitles.append(meeting.title)
                continue
            }
            do {
                let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
                try store.removeTranscription(in: dir)
                invalidateFolderSize(dir)
                meetingErrors.removeValue(forKey: dir.standardizedFileURL.path)
                revertedTitles.append(meeting.title)
            } catch {
                failure = error.localizedDescription
            }
        }

        if !revertedTitles.isEmpty {
            loadRecentMeetings()
            contentRevision &+= 1
        }

        windowMessage = nil
        if let failure {
            windowMessage = "Could not remove transcription: \(failure)"
        } else if !busyTitles.isEmpty {
            windowMessage = busyTitles.count == 1
                ? "Skipped \"\(busyTitles[0])\" — still transcribing."
                : "Skipped \(busyTitles.count) meetings — still transcribing."
        } else if revertedTitles.count == 1 {
            statusMessage = "Removed transcription for \"\(revertedTitles[0])\"."
        } else if revertedTitles.count > 1 {
            statusMessage = "Removed transcriptions for \(revertedTitles.count) meetings."
        }
        return revertedTitles.count
    }

    /// Renames a meeting's display title in place — `meta.json` is rewritten and
    /// the Markdown artifacts re-rendered (via `MeetingStore.renameMeeting`).
    /// A user-chosen title is durable: summarization only ever overwrites
    /// placeholder titles (`MeetingMetadata.isPlaceholderTitle`).
    ///
    /// Returns why the title stays, for the meeting's page; nil when it is
    /// saved or there was nothing to change.
    @discardableResult
    public func renameMeeting(_ meeting: RecentMeeting, to newTitle: String) -> String? {
        let trimmed = TypedTitle.clean(newTitle)
        guard !trimmed.isEmpty, trimmed != meeting.title else { return nil }
        return retitle(meeting) { store, dir in
            try store.renameMeeting(in: dir, to: trimmed)
            self.titled(trimmed, dir)
        }
    }

    /// The same for a title nobody confirmed with Return: another one the meeting got meanwhile stays.
    func renameMeeting(_ meeting: RecentMeeting, to title: TypedTitle) -> String? {
        retitle(meeting) { store, dir in
            let verdict = try store.renameMeeting(in: dir, to: title)
            self.settled(title, verdict, dir)
        }
    }

    private func retitle(_ meeting: RecentMeeting, _ write: (MeetingStore, URL) throws -> Void) -> String? {
        let dir = meeting.directory
        guard !isProcessingMeeting(dir) else {
            statusMessage = "\"\(meeting.title)\" is still transcribing — rename it when it finishes."
            return MeetingText.renameWhileBusy
        }
        do {
            try write(MeetingStore(baseDir: dir.deletingLastPathComponent()), dir)
            invalidateFolderSize(dir)
            loadRecentMeetings()
            contentRevision &+= 1
            return nil
        } catch {
            statusMessage = "Could not rename: \(error.localizedDescription)"
            return MeetingText.notRenamed(error.localizedDescription)
        }
    }

    private func settled(_ title: TypedTitle, _ verdict: TypedTitle.Verdict, _ dir: URL) {
        switch verdict {
        case .write: titled(title.title, dir)
        case .nothing: break
        case .keepTheOther: unusedTitles[dir.standardizedFileURL.path] = title.title
        }
    }

    private func titled(_ title: String, _ dir: URL) {
        dismissUnusedTitle(at: dir)
        statusMessage = "Renamed to \"\(title)\"."
    }

    /// Work on a meeting, said before it begins and after it ended: a title being typed on its page is saved before.
    enum MeetingJob { case begins(URL), ended(URL) }
    let jobs = PassthroughSubject<MeetingJob, Never>()

    /// The title in its `meta.json`; nil when it can't be read.
    func storedTitle(in dir: URL) -> String? { try? MeetingStore(baseDir: dir.deletingLastPathComponent()).loadMetadata(in: dir).title }

    /// A typed title that couldn't be saved when its field was left.
    struct WaitingTitle: Equatable {
        var typed: TypedTitle
        /// As under the field.
        var reason: String

        var title: String { typed.title }
    }

    /// By standardized path. Written when the job on the meeting ends, when Kleoth is used again, and at the quit.
    @Published private(set) var waitingTitles: [String: WaitingTitle] = [:]
    /// Those that were not written: the meeting had got another title. Until ✕, or the next rename.
    @Published private(set) var unusedTitles: [String: String] = [:]

    func waitingTitle(of meeting: RecentMeeting) -> WaitingTitle? {
        waitingTitles.isEmpty ? nil : waitingTitles[meeting.directory.standardizedFileURL.path]
    }

    func unusedTitle(of meeting: RecentMeeting) -> String? {
        unusedTitles.isEmpty ? nil : unusedTitles[meeting.directory.standardizedFileURL.path]
    }

    func dismissUnusedTitle(at dir: URL) {
        if !unusedTitles.isEmpty { unusedTitles[dir.standardizedFileURL.path] = nil }
    }

    /// For a title `renameMeeting` refused, with its reason.
    func keepTitle(_ title: TypedTitle, for meeting: RecentMeeting, reason: String) {
        waitingTitles[meeting.directory.standardizedFileURL.path] = WaitingTitle(typed: title, reason: reason)
    }

    /// The field has it again.
    func takeWaitingTitle(of meeting: RecentMeeting) -> TypedTitle? {
        waitingTitles.removeValue(forKey: meeting.directory.standardizedFileURL.path)?.typed
    }

    /// All of them at the quit; before it only those no job is running on.
    func writeWaitingTitles(isQuitting: Bool = false) {
        var isWritten = false
        for path in Array(waitingTitles.keys) where isQuitting || !processingPaths.contains(path) {
            if writeWaitingTitle(at: path) { isWritten = true }
        }
        if isWritten, !isQuitting { loadRecentMeetings() }
    }

    /// Whether the meeting's title is settled now. The list isn't read again here.
    @discardableResult
    private func writeWaitingTitle(at key: String) -> Bool {
        let dir = URL(fileURLWithPath: key)
        guard let waiting = waitingTitles[key] else { return false }
        // In the Trash: nothing to rename.
        guard !waiting.title.isEmpty, !MeetingStore.isGone(dir) else {
            waitingTitles[key] = nil
            return false
        }
        // On a disk that isn't there now: it waits.
        guard FileManager.default.fileExists(atPath: dir.path) else { return false }
        do {
            let verdict = try MeetingStore(baseDir: dir.deletingLastPathComponent()).renameMeeting(in: dir, to: waiting.typed)
            waitingTitles[key] = nil
            settled(waiting.typed, verdict, dir)
            contentRevision &+= 1
            return true
        } catch {
            log.error("the typed title of \(dir.lastPathComponent, privacy: .public) was not saved: \(error.localizedDescription, privacy: .public)")
            statusMessage = "Could not rename: \(error.localizedDescription)"
            let reason = MeetingText.notRenamed(error.localizedDescription)
            if waiting.reason != reason { waitingTitles[key]?.reason = reason }
            return false
        }
    }

    /// Titles that wait or are being typed. What the job makes of the meeting's title is what they replace.
    private func jobBegins(_ dir: URL) {
        jobs.send(.begins(dir))
        let key = dir.standardizedFileURL.path
        guard waitingTitles[key] != nil else { return }
        writeWaitingTitle(at: key)
        if waitingTitles[key] != nil { waitingTitles[key]?.typed.jobBegan(file: storedTitle(in: dir)) }
    }

    private func jobEnded(_ dir: URL) {
        let key = dir.standardizedFileURL.path
        if waitingTitles[key] != nil {
            waitingTitles[key]?.typed.jobEnded(file: storedTitle(in: dir))
            writeWaitingTitle(at: key)
        }
        jobs.send(.ended(dir))
    }

    // MARK: - Pipeline

    /// Appends a job to the strict FIFO pipeline queue (see `pipelineQueueTail`).
    /// Jobs hop onto the main actor for state updates; the heavy lifting inside
    /// (WhisperKit, uploads) suspends it rather than blocking.
    ///
    /// Internal (not private) so the screen-recording transcription job can
    /// share the queue: every `LocalTranscriber` run loads its own ~600 MB
    /// WhisperKit, so two engines must never run at once.
    ///
    /// `dir`: the meeting the job transcribes, which says "Waiting" until the
    /// job starts. Jobs for anything else pass none.
    func enqueuePipelineJob(for dir: URL? = nil, _ job: @escaping @MainActor @Sendable () async -> Void) {
        let previous = pipelineQueueTail
        pipelineJobsPending += 1
        pipelineQueueTail = Task { @MainActor [weak self] in
            await previous?.value
            if let dir { self?.setWork(.transcribing, on: dir) }
            await job()
            self?.pipelineJobsPending -= 1
        }
    }

    /// Jobs queued or running on the pipeline queue, whoever queued them (meetings, screen-recording
    /// and dictation transcriptions, local covers). The updater holds a relaunch while it is above 0.
    private(set) var pipelineJobsPending = 0

    /// Whether this meeting folder is queued for or undergoing background
    /// processing — gates per-meeting actions (re-transcribe etc.) and drives
    /// the in-row spinner.
    public func isProcessingMeeting(_ dir: URL) -> Bool {
        processingPaths.contains(dir.standardizedFileURL.path)
    }

    /// The meeting's one state and what else there is to say about it, from
    /// its row (disk) and what this launch knows.
    func condition(of meeting: RecentMeeting) -> MeetingCondition {
        let key = meeting.directory.standardizedFileURL.path
        var status = meeting.status
        if microphoneLostInMemory.contains(key) { status.microphoneMissing = true }
        return MeetingCondition(MeetingFacts(
            isRecording: activeRecordingDir?.standardizedFileURL.path == key,
            work: meetingWork[key],
            hasTranscript: meeting.isProcessed,
            hasSummary: meeting.hasSummary,
            status: status,
            message: meetingErrors[key],
            damagedLanes: laneNotes[key] ?? (microphonePartlyLost.contains(key) ? Self.microphonePartlyLostMessage : nil),
            hidesFailure: hiddenFailures.contains(key),
            hidesLaneNotes: dismissedLaneNotes.contains(key),
            hidesOutdatedSummary: hiddenOutdatedSummaries.contains(key)
        ))
    }

    /// ✕ on a note. A failure is dismissed for good, in `status.json`; the
    /// others for this launch.
    func dismiss(_ note: MeetingNote, in dir: URL) {
        let key = dir.standardizedFileURL.path
        switch note.kind {
        case .message:
            meetingErrors.removeValue(forKey: key)
        case .failure, .notSent:
            if DemoMode.isOn || (try? statusStore.dismissFailure(at: Date(), in: dir)) == nil {
                hiddenFailures.insert(key)
            } else {
                refreshStatus(dir)
            }
        case .outdatedSummary:
            hiddenOutdatedSummaries.insert(key)
        case .missingMicrophone, .damagedLane:
            dismissedLaneNotes.insert(key)
        }
    }

    /// Try Again: the step that failed, with the same engine. Each run checks
    /// the settings, the key and a running job itself, so a second click does
    /// nothing. `receiver`: who the page named for the transcript.
    func retry(_ retry: MeetingRetry, _ meeting: RecentMeeting, receiver: SummaryReceiver) async {
        switch retry {
        case .summarize: await summarize(meeting, receiver: receiver)
        case .transcribeInCloud: await fullyTranscribe(meeting, receiver: receiver)
        case .transcribeOnDevice: await transcribeOnDevice(meeting, receiver: receiver)
        }
    }

    /// Set only by `showInDemo`, on the main actor, before the pictures that show it.
    nonisolated(unsafe) private static var demoMicrophoneStatus: AVAuthorizationStatus?

    /// What Settings shows in a demo picture. `calendar`: allowed, refused or
    /// (nil) never asked. Nothing is written, and nothing gets the invented
    /// keys: what runs asks `AppConfig`, which has none on a demo launch.
    func showInDemo(
        settings: KleothCore.Settings?, credentials: Credentials?, providerStatus: ProviderStatus?,
        calendar: Bool? = nil, microphone: AVAuthorizationStatus? = nil
    ) {
        guard DemoMode.isOn else { return }
        if let settings { self.settings = settings }
        if let credentials { self.credentials = credentials }
        calendarAuthorized = calendar == true
        demoCalendarRefused = calendar == false
        Self.demoMicrophoneStatus = microphone
        self.providerStatus = providerStatus
        objectWillChange.send()
    }

    /// In place of the on-device engine, which does nothing in a demo launch.
    var demoTranscriber: (any Transcriber)? {
        get { DemoMode.isOn ? heldTranscriber : nil }
        set { heldTranscriber = newValue }
    }
    private var heldTranscriber: (any Transcriber)?

    /// The states of a demo film's meetings (`work` and `messages` by standardized path).
    func showInDemo(
        work: [String: MeetingWork] = [:], messages: [String: String] = [:], uploaded: Double? = nil,
        startFailure: String? = nil, recordingSince since: Date? = nil, upcoming: [CalendarLookup.Upcoming] = [], providerStatus: ProviderStatus?
    ) {
        guard DemoMode.isOn else { return }
        recordingSince = since
        isRecording = since != nil
        upcomingEvents = upcoming
        meetingErrors = messages
        transcriptionProgress = uploaded
        meetingWork = work
        processingPaths = Set(work.keys)
        isProcessing = !work.isEmpty
        self.startFailure = startFailure
        self.providerStatus = providerStatus
        loadRecentMeetings()
    }

    /// What a meeting says when sides of it can never be read (lane →
    /// the name its file is kept under), or nil when none.
    nonisolated static func unusableLanesMessage(_ lanes: [String: String]) -> String? {
        let mic = lanes[Recorder.micFileName]
        let system = lanes[Recorder.systemFileName]
        switch (mic, system) {
        case let (mic?, system?):
            return "This meeting's audio could not be read; it is kept in the meeting folder as \(mic) and \(system)."
        case let (mic?, nil):
            return "Your microphone's audio could not be read; it is kept in the meeting folder as \(mic)."
        case let (nil, system?):
            return "The other side's audio could not be read; it is kept in the meeting folder as \(system)."
        case (nil, nil):
            return nil
        }
    }

    /// Says a problem where `MeetingProblem.outcome` puts it: kept in the
    /// meeting's `status.json` (in memory when that can't be written, and on
    /// a demo launch), on the meeting for this launch, or in the popover's
    /// status line, which every one but `.nothing` also gets. `dir` nil: the
    /// status line only. The log never gets the message.
    /// Returns the message that only the status line says.
    @discardableResult
    private func report(_ problem: MeetingProblem, in dir: URL?, busy: Bool = false) -> String? {
        switch problem.outcome(busy: busy) {
        case .keep(let step, let message, let engine):
            log.error("\(dir?.lastPathComponent ?? "an import", privacy: .public): \(step.rawValue, privacy: .public) failed")
            keep("\(step.title): \(message)", in: dir) {
                try statusStore.recordFailure(step, message: message, engine: engine, at: Date(), in: $0)
            }
        case .notSent(let message):
            log.notice("\(dir?.lastPathComponent ?? "an import", privacy: .public): summary not sent, the AI is another one")
            keep("\(MeetingFailure.notSentTitle): \(message)", in: dir) {
                try statusStore.recordFailure(.summary, message: message, notSent: true, at: Date(), in: $0)
            }
        case .thisLaunch(let message):
            statusMessage = message
            if let dir { meetingErrors[dir.standardizedFileURL.path] = message }
        case .statusLine(let message):
            statusMessage = message
            return message
        case .nothing:
            break
        }
        return nil
    }

    /// `line` in the popover, and on the meeting through `write`; in memory
    /// when `status.json` can't take it.
    private func keep(_ line: String, in dir: URL?, write: (URL) throws -> Void) {
        statusMessage = line
        guard let dir else { return }
        let key = dir.standardizedFileURL.path
        hiddenFailures.remove(key)
        meetingErrors.removeValue(forKey: key)
        do {
            guard !DemoMode.isOn else { throw CocoaError(.fileWriteNoPermission) }
            try write(dir)
            refreshStatus(dir)
        } catch {
            meetingErrors[key] = line
        }
    }

    /// The problem when no summarizer could be made (none set up, a CLI that
    /// is gone, a local server that doesn't answer). `asked`: the user clicked
    /// Summarize on this meeting.
    private func noSummaryAI(_ error: any Error, asked: Bool) -> MeetingProblem {
        .noSummaryAI(error as? ProviderError ?? .backend(MeetingProblem.reason(for: error)),
                     picked: settings.providerSettings.pick != nil, asked: asked)
    }

    /// The summarizer for a transcription's summary, or why there is none.
    /// The transcript is made either way.
    private func makeSummarizer(for receiver: SummaryReceiver?) async
        -> (Summarizer?, ProviderFactory.Selection?, MeetingProblem?) {
        do {
            let (summarizer, selection) = try await AppConfig.makeSummarizer()
            if isStill(receiver, selection) { return (summarizer, selection, nil) }
            await refreshProviderStatus()
            return (nil, nil, .receiverChanged(selection.provider))
        } catch {
            return (nil, nil, noSummaryAI(error, asked: false))
        }
    }

    /// Whether the AI found now is the one the page named; yes when it named none.
    private func isStill(_ receiver: SummaryReceiver?, _ found: ProviderFactory.Selection) -> Bool {
        receiver?.isStill(found.provider, localServer: settings.effectiveProviderSettings.localServerURL) ?? true
    }

    /// Reads the folder's `status.json` again into its row.
    private func refreshStatus(_ dir: URL) {
        let folder = dir.standardizedFileURL
        guard let index = recentMeetings.firstIndex(where: { $0.directory.standardizedFileURL == folder }) else { return }
        let status = statusStore.load(in: dir)
        if recentMeetings[index].status != status { recentMeetings[index].status = status }
    }

    /// Nothing of the microphone was recorded: kept with the meeting, or for
    /// this launch when `status.json` can't be written.
    private func recordMissingMicrophone(in dir: URL) {
        if DemoMode.isOn || (try? statusStore.recordMissingMicrophone(in: dir)) == nil {
            microphoneLostInMemory.insert(dir.standardizedFileURL.path)
        } else {
            refreshStatus(dir)
        }
    }

    /// Marks a folder as queued/processing and refreshes the list so its row
    /// appears (with a spinner) immediately. Idempotent. A fresh attempt also
    /// clears what this launch said about the folder; a failure in
    /// `status.json` stays, hidden by the work, until the run ends: a quit
    /// in between keeps the reason.
    private func markProcessing(_ dir: URL, as work: MeetingWork, reloads: Bool = true) {
        let key = dir.standardizedFileURL.path
        if !processingPaths.contains(key) { jobBegins(dir) }
        processingPaths.insert(key)
        meetingWork[key] = work
        meetingErrors.removeValue(forKey: key)
        hiddenOutdatedSummaries.remove(key)
        isProcessing = true
        if reloads { loadRecentMeetings() }
    }

    /// The marked folder's next step; nothing once its run has ended.
    private func setWork(_ work: MeetingWork, on dir: URL) {
        let key = dir.standardizedFileURL.path
        guard processingPaths.contains(key), meetingWork[key] != work else { return }
        meetingWork[key] = work
    }

    /// `MeetingPipeline.run`'s `onPhase` for the folder.
    private func phaseReporter(for dir: URL?) -> (@Sendable (MeetingPipeline.Phase) -> Void)? {
        guard let dir else { return nil }
        let records = !DemoMode.isOn
        return { [weak self] phase in
            // At once, not on the main actor: a quit may come next.
            if records, phase == .summarizing { try? MeetingStatusStore().recordSummaryStart(at: Date(), in: dir) }
            Task { @MainActor in self?.setWork(phase == .summarizing ? .summarizing : .transcribing, on: dir) }
        }
    }

    /// Clears a folder's processing mark and refreshes the list, so a finished
    /// run flips its row to the saved meeting and a failed one resurfaces the
    /// audio as "Untranscribed".
    private func unmarkProcessing(_ dir: URL) {
        processingPaths.remove(dir.standardizedFileURL.path)
        meetingWork.removeValue(forKey: dir.standardizedFileURL.path)
        isProcessing = !processingPaths.isEmpty
        jobEnded(dir)
        // A pipeline run writes new artifacts into the folder — its cached size
        // is stale now; the next list reload re-enumerates it in the background.
        invalidateFolderSize(dir)
        loadRecentMeetings()
    }

    /// One background pipeline run (transcribe → optional summarize → save).
    /// Runs strictly serialized via `enqueuePipelineJob`; never blocks the UI or
    /// the record button.
    private func runPipeline(
        audioFile: URL,
        title: String,
        meetingDir: URL?,
        startedAt: Date,
        participants: [String] = [],
        otherAttendees: Int? = nil,
        recoveredCalendar: CalendarLookup.Info? = nil,
        receiver: SummaryReceiver? = nil
    ) async {
        if let meetingDir { markProcessing(meetingDir, as: .transcribing) }  // idempotent re-mark

        // Default engine: free, on-device, private (WhisperKit / Whisper on Apple
        // Silicon). Works for every language — including Russian — with automatic
        // language detection, no API key, and no network after the one-time model
        // download. The paid SOTA path is the explicit "Fully transcribe" action.
        var channelFiles: [URL] = []
        if let meetingDir {
            // `Recorder` writes these per-channel files; transcribing them
            // separately gives free "You" vs "Them" attribution.
            let mic = meetingDir.appendingPathComponent("mic.m4a")
            let system = meetingDir.appendingPathComponent("system.m4a")
            channelFiles = [mic, system].filter { FileManager.default.fileExists(atPath: $0.path) }
        }

        // The meeting's own meta.json, when it has one (every meeting since
        // `stop()` writes it; a reverted one keeps it): its context always,
        // its participants when this naming has none, and its title unless
        // that is a placeholder while this one is real. Both placeholders →
        // the stored one, which names the service ("Recording · Zoom · …")
        // where a recovered title can't.
        let existing = meetingDir.flatMap { loadMetadataIfPresent(in: $0) }
        let storedTitle = existing?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keepsStoredTitle = !storedTitle.isEmpty
            && (!MeetingMetadata.isPlaceholderTitle(storedTitle) || MeetingMetadata.isPlaceholderTitle(title))
        let resolvedTitle = keepsStoredTitle ? storedTitle : title
        let resolvedParticipants = participants.isEmpty ? (existing?.participants ?? []) : participants
        // The count goes with the participants it was read with (the one-to-one rule).
        let resolvedOtherAttendees = participants.isEmpty ? existing?.context?.calendarOtherAttendees : otherAttendees
        let transcriber: any Transcriber = demoTranscriber ?? LocalTranscriber(
            channelFiles: channelFiles,
            language: Self.normalizedTranscriptionLanguage(settings.transcriptionLanguage),
            // Real pauses, so the transcript splits into turns; never `.segments`
            // here — demo-mode §6 #2.
            timing: .speechRuns
        )
        let tier = TranscriptTier.local
        let options = ScribeOptions()
        if channelFiles.count == 2, let meetingDir {
            // Label the local channel with the user's real name (from onboarding)
            // when set, so their own voice reads as e.g. "Anna" rather than "You";
            // the remote channel is "Them" — or the one other person of a
            // one-to-one calendar call — until renamed after the meeting.
            writeDefaultSpeakerMapIfNeeded(
                MeetingNaming.defaultSpeakerNames(
                    userName: userName, participants: resolvedParticipants, otherAttendees: resolvedOtherAttendees
                ),
                in: meetingDir
            )
        }

        // Summarize only when a provider can be resolved for the summary task.
        // The problem is said after the run: saving the transcript removes any failure.
        let (summarizer, summarySelection, summaryProblem) = await makeSummarizer(for: receiver)
        let canSummarize = (summarizer != nil)

        let store = MeetingStore(baseDir: settings.outputDir)
        let pipeline = MeetingPipeline(transcriber: transcriber, summarizer: summarizer, store: store)

        let metadata = MeetingMetadata(
            title: resolvedTitle,
            date: Self.dayString(startedAt),
            startedAt: Self.isoDateTime(startedAt),
            participants: resolvedParticipants,
            consentAcknowledged: consentAcknowledged,
            model: summarySelection?.model,
            transcriptTier: tier,
            summaryProvider: summarySelection?.provider.rawValue,
            // Written once, at stop; every rewrite carries it (§4.5). An old
            // meeting's context without calendar fields takes a recovered event's.
            context: MeetingContext.recovered(existing?.context, facts: recoveredCalendar)
        )

        // Folder-backed runs surface progress on their in-list spinner row, so
        // the transient status line stays quiet for them. An imported file has
        // no visible row until it saves (its folder holds no audio yet), so the
        // status line is its only progress surface.
        let hasListRow = meetingDir.map { Self.meetingAudioURL(in: $0) != nil } ?? false
        if !hasListRow {
            statusMessage = canSummarize ? "Transcribing and summarizing…" : "Transcribing…"
        }

        // Personal context (design 2026-12-06): only for a summary; nil with the switch off.
        let background = await personalContextBlock(summarizing: canSummarize, meetingDir: meetingDir, metadata: metadata)

        do {
            let result = try await pipeline.run(
                audioFile: audioFile,
                metadata: metadata,
                options: options,
                summarize: canSummarize,
                meetingDir: meetingDir,
                personalContext: background,
                onPhase: phaseReporter(for: meetingDir)
            )

            // Re-scan from disk so the saved meeting (with its real startedAt)
            // lands in the list in the right position — the disk is the source
            // of truth now that one meeting is one folder. Unmark first so the
            // now-complete folder shows as saved (with its final, fully-written
            // audio probed for duration).
            if let meetingDir { unmarkProcessing(meetingDir) } else { loadRecentMeetings() }
            contentRevision &+= 1
            if result.summary != nil {
                CoverController.shared?.summaryWritten(in: result.meetingDir)
                AfterMeetingController.shared?.summaryWritten(in: result.meetingDir)
            }
            // The result's folder, not `meetingDir`: an import whose folder
            // could not be made up front saved into one the pipeline derived.
            statusMessage = "Saved \"\(resolvedTitle)\"."
            if let problem = result.summaryError.map(MeetingProblem.summaryFailed) ?? summaryProblem {
                report(problem, in: result.meetingDir)
            }
        } catch {
            // The audio is safe on disk — only processing failed. Unmark and
            // re-scan so the recording reappears as an "Untranscribed" item that
            // can be re-transcribed in place. Without this it silently drops off
            // the list and looks as though the whole meeting was lost.
            if let meetingDir { unmarkProcessing(meetingDir) } else { loadRecentMeetings() }
            contentRevision &+= 1
            // A failed import leaves a folder with nothing in it, which no
            // list shows: the status line only.
            let isListed = hasListRow || existing != nil
            report(.transcription(error, .onDevice), in: isListed ? meetingDir : nil)
        }
    }

    /// Re-transcribes an existing meeting with ElevenLabs Scribe (cloud, diarized)
    /// in place — the opt-in paid upgrade from the free on-device transcript. Reuses
    /// the meeting's folder, audio, and original metadata, keeps any speaker map,
    /// and re-summarizes when an OpenRouter key is configured. Queued behind any
    /// in-flight pipeline work; the meeting's row spins while it waits and runs.
    public func fullyTranscribe(_ meeting: RecentMeeting, receiver: SummaryReceiver? = nil) async {
        let dir = meeting.directory
        guard !isProcessingMeeting(dir) else { return }  // already queued or running
        // Before the key check: config.json's key alone is not the user's pick.
        guard !refusedUntilSettingsReadable(dir) else { return }
        guard let elevenKey = credentials.elevenLabsKey, !elevenKey.isEmpty else {
            report(.passing(SettingsText.cloudKeyMissing), in: dir)
            return
        }
        // A quit's or a crash's leftover: its lanes finished first.
        guard await finishLeftoverBeforeTranscribing(meeting), !isProcessingMeeting(dir) else { return }
        guard await checkAudioToTranscribe(meeting), !isProcessingMeeting(dir) else { return }

        markProcessing(dir, as: .waiting)
        enqueuePipelineJob(for: dir) { [weak self] in
            await self?.runFullTranscription(of: meeting, elevenKey: elevenKey, receiver: receiver)
        }
    }

    /// The queued worker behind `fullyTranscribe` — does the actual Scribe pass.
    private func runFullTranscription(of meeting: RecentMeeting, elevenKey: String, receiver: SummaryReceiver?) async {
        let dir = meeting.directory
        await Self.rebuildCombinedAudioIfMissing(in: dir)
        guard let audio = Self.meetingAudioURL(in: dir) else {
            unmarkProcessing(dir)
            report(.passing("No audio found for \"\(meeting.title)\" to transcribe."), in: dir)
            return
        }

        // Start indeterminate ("preparing/mixing" has no measurable progress); the
        // determinate bar appears once the upload begins and reports bytes sent.
        transcriptionProgress = nil
        statusMessage = "Preparing audio for ElevenLabs Scribe…"

        let transport = URLSessionTransport()
        let fm = FileManager.default

        // Preserve the meeting's original metadata (its context included);
        // only the tier, model, and cost change. The pipeline re-applies any
        // existing speakers.json. A folder without meta.json (recorded before
        // `stop()` wrote one for every meeting, or whose write failed) would
        // get a dir-name title dated today from `loadMetadata`'s fallback —
        // build a real record instead (correct start time, calendar title when
        // one matches, else the recovered placeholder so the summary's title
        // can adopt). It has no context to carry: that lives only in meta.json.
        var metadata: MeetingMetadata
        // With the participants, for the one-to-one rule.
        let otherAttendees: Int?
        if fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path) {
            metadata = loadMetadata(in: dir)
            otherAttendees = metadata.context?.calendarOtherAttendees
        } else {
            let started = meeting.startedAt ?? Self.folderDate(dir) ?? Date()
            let naming = await recoveredCalendarNaming(title: meeting.title, startedAt: started)
            otherAttendees = naming.otherAttendees
            metadata = MeetingMetadata(
                title: naming.title,
                date: Self.dayString(started),
                startedAt: Self.isoDateTime(started),
                participants: naming.participants,
                consentAcknowledged: consentAcknowledged,
                // The whole recovered event, as stop() would have stored it.
                context: MeetingContext.recovered(nil, facts: naming.facts)
            )
        }

        // Validated mono-Scribe path: when both per-channel files exist, mix
        // mic+system to mono (1× cost, correct duration) and attribute each word
        // to You/Them by channel energy. Otherwise fall back to a single-channel
        // Scribe request with its default diarization.
        let mic = dir.appendingPathComponent("mic.m4a")
        let system = dir.appendingPathComponent("system.m4a")
        let transcriber: any Transcriber
        if fm.fileExists(atPath: mic.path), fm.fileExists(atPath: system.path) {
            transcriber = ChannelAttributedScribeTranscriber(
                scribe: ScribeClient(apiKey: elevenKey, transport: transport),
                micURL: mic,
                systemURL: system
            )
            writeDefaultSpeakerMapIfNeeded(
                MeetingNaming.defaultSpeakerNames(
                    userName: userName, participants: metadata.participants, otherAttendees: otherAttendees
                ),
                in: dir
            )
        } else {
            transcriber = ScribeClient(apiKey: elevenKey, transport: transport)
        }

        // The problem is said after the run: saving the transcript removes any failure.
        let (summarizer, summarySelection, summaryProblem) = await makeSummarizer(for: receiver)
        let canSummarize = (summarizer != nil)

        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
        let pipeline = MeetingPipeline(transcriber: transcriber, summarizer: summarizer, store: store)
        // The transcript in the folder stays until the new one is there:
        // `MeetingStore.save` puts it away then.
        metadata.transcriptTier = TranscriptTier.sotaScribe
        if canSummarize {
            metadata.model = summarySelection?.model
            metadata.summaryProvider = summarySelection?.provider.rawValue
        }

        // The attributed transcriber handles channels internally and the plain
        // fallback uses single-channel diarization, so multi-channel is never set.
        // The personal dictionary rides along as keyterms, as on a dictation.
        var options = ScribeOptions.meeting(keyterms: AppConfig.dictionaryStore.sentTerms())
        options.useMultiChannel = false
        // Surface the multipart upload's progress as a determinate bar; once the
        // bytes are sent (frac == 1), clear it so the UI switches to an
        // indeterminate "transcribing server-side" phase (Scribe gives no
        // progress while it works).
        options.onUploadProgress = { [weak self] frac in
            Task { @MainActor in
                guard let self else { return }
                if frac < 1.0 {
                    self.transcriptionProgress = frac
                    self.statusMessage = "Uploading to ElevenLabs… \(Int(frac * 100))%"
                } else {
                    self.transcriptionProgress = nil
                    self.statusMessage = "Transcribing on ElevenLabs (server-side)…"
                }
            }
        }

        // Personal context (design 2026-12-06): only for a summary; nil with the switch off.
        let background = await personalContextBlock(summarizing: canSummarize, meetingDir: dir, metadata: metadata)

        do {
            let result = try await pipeline.run(
                audioFile: audio,
                metadata: metadata,
                options: options,
                summarize: canSummarize,
                meetingDir: dir,
                personalContext: background,
                onPhase: phaseReporter(for: dir)
            )
            unmarkProcessing(dir)
            contentRevision &+= 1
            if result.summary != nil {
                CoverController.shared?.summaryWritten(in: result.meetingDir)
                AfterMeetingController.shared?.summaryWritten(in: result.meetingDir)
            }
            transcriptionProgress = nil
            statusMessage = "Fully transcribed \"\(metadata.title)\"."
            if let problem = result.summaryError.map(MeetingProblem.summaryFailed) ?? summaryProblem {
                report(problem, in: result.meetingDir)
            }
        } catch {
            unmarkProcessing(dir)
            contentRevision &+= 1
            transcriptionProgress = nil
            report(.transcription(error, .cloud), in: dir)
        }
    }

    /// The queued worker behind `transcribeOnDevice` for a meeting that has a
    /// transcript. Deliberately does NOT reuse `runPipeline`, which rebuilds
    /// the metadata (it carries only the stored title, participants and
    /// context), where this keeps the stored record whole.
    private func runOnDeviceTranscription(of meeting: RecentMeeting, receiver: SummaryReceiver?) async {
        let dir = meeting.directory
        await Self.rebuildCombinedAudioIfMissing(in: dir)
        guard let audio = Self.meetingAudioURL(in: dir) else {
            unmarkProcessing(dir)
            report(.passing("No audio found for \"\(meeting.title)\" to transcribe."), in: dir)
            return
        }

        let fm = FileManager.default
        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())

        // Preserve the meeting's existing metadata (its context included); only
        // tier/model/cost change (mirrors `runFullTranscription`, including the
        // recovered record for a meta-less folder — shouldn't happen here, but
        // degrade identically; such a folder has no context to carry).
        var metadata: MeetingMetadata
        // With the participants, for the one-to-one rule.
        let otherAttendees: Int?
        if fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path) {
            metadata = loadMetadata(in: dir)
            otherAttendees = metadata.context?.calendarOtherAttendees
        } else {
            let started = meeting.startedAt ?? Self.folderDate(dir) ?? Date()
            let naming = await recoveredCalendarNaming(title: meeting.title, startedAt: started)
            otherAttendees = naming.otherAttendees
            metadata = MeetingMetadata(
                title: naming.title,
                date: Self.dayString(started),
                startedAt: Self.isoDateTime(started),
                participants: naming.participants,
                consentAcknowledged: consentAcknowledged,
                // The whole recovered event, as stop() would have stored it.
                context: MeetingContext.recovered(nil, facts: naming.facts)
            )
        }

        // The transcript in the folder stays until the new one is there:
        // `MeetingStore.save` puts it away then.
        metadata.transcriptTier = TranscriptTier.local

        // Per-channel files give free You/Them attribution, exactly like a live
        // run. With them gone, LocalTranscriber falls back to the combined file —
        // single-channel, so speaker ids may not mean mic/system (same accepted
        // caveat as the single-file Scribe fallback). speakers.json is shared
        // across tiers by design: both engines emit speaker_0=mic /
        // speaker_1=system for 2-channel captures.
        let mic = dir.appendingPathComponent("mic.m4a")
        let system = dir.appendingPathComponent("system.m4a")
        let channelFiles = [mic, system].filter { fm.fileExists(atPath: $0.path) }
        let transcriber: any Transcriber = demoTranscriber ?? LocalTranscriber(
            channelFiles: channelFiles,
            language: Self.normalizedTranscriptionLanguage(settings.transcriptionLanguage),
            // Real pauses, so the transcript splits into turns; never `.segments`
            // here — demo-mode §6 #2.
            timing: .speechRuns
        )
        if channelFiles.count == 2 {
            writeDefaultSpeakerMapIfNeeded(
                MeetingNaming.defaultSpeakerNames(
                    userName: userName, participants: metadata.participants, otherAttendees: otherAttendees
                ),
                in: dir
            )
        }

        // The problem is said after the run: saving the transcript removes any failure.
        let (summarizer, summarySelection, summaryProblem) = await makeSummarizer(for: receiver)
        let canSummarize = (summarizer != nil)
        if canSummarize {
            metadata.model = summarySelection?.model
            metadata.summaryProvider = summarySelection?.provider.rawValue
        }

        let pipeline = MeetingPipeline(transcriber: transcriber, summarizer: summarizer, store: store)
        // Personal context (design 2026-12-06): only for a summary; nil with the switch off.
        let background = await personalContextBlock(summarizing: canSummarize, meetingDir: dir, metadata: metadata)

        do {
            let result = try await pipeline.run(
                audioFile: audio,
                metadata: metadata,
                options: ScribeOptions(),
                summarize: canSummarize,
                meetingDir: dir,
                personalContext: background,
                onPhase: phaseReporter(for: dir)
            )
            unmarkProcessing(dir)
            contentRevision &+= 1
            if result.summary != nil {
                CoverController.shared?.summaryWritten(in: result.meetingDir)
                AfterMeetingController.shared?.summaryWritten(in: result.meetingDir)
            }
            statusMessage = "Transcribed \"\(metadata.title)\" on-device."
            if let problem = result.summaryError.map(MeetingProblem.summaryFailed) ?? summaryProblem {
                report(problem, in: result.meetingDir)
            }
        } catch {
            unmarkProcessing(dir)
            contentRevision &+= 1
            report(.transcription(error, .onDevice), in: dir)
        }
    }

    /// Makes an archived transcript variant the active one (see
    /// `MeetingStore.activateVariant`): the current set is archived, the target
    /// promoted, Markdown re-rendered, and the meta tier/model/cost swapped.
    public func switchVariant(_ meeting: RecentMeeting, to tier: String) {
        let dir = meeting.directory
        guard !isProcessingMeeting(dir) else { return }
        do {
            let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
            try store.activateVariant(tier, in: dir)
            // What this launch closed or said was the other version's.
            let key = dir.standardizedFileURL.path
            meetingErrors.removeValue(forKey: key)
            hiddenFailures.remove(key)
            hiddenOutdatedSummaries.remove(key)
            invalidateFolderSize(dir)
            loadRecentMeetings()  // the row badge reads metadata.transcriptTier
            contentRevision &+= 1
            statusMessage = "Switched \"\(meeting.title)\" to the \(TranscriptTier.label(tier)) transcript."
        } catch {
            report(.passing("Could not switch transcript: \(MeetingProblem.reason(for: error))"), in: dir)
        }
    }

    /// Transcribes a saved meeting in place with the free on-device engine.
    /// Queued: several can be kicked off back-to-back and they run one at a
    /// time. Whether it has a transcript is read from its folder when the job
    /// starts, not taken from what a view or a list knew: one that is there
    /// becomes a saved version once the new one is written, and with
    /// `onlyWithoutTranscript` (Kleoth itself, not a click) it is left alone.
    public func transcribeOnDevice(
        _ meeting: RecentMeeting, receiver: SummaryReceiver? = nil, onlyWithoutTranscript: Bool = false
    ) async {
        guard let audio = await audioToTranscribe(meeting) else { return }
        queueOnDevice(meeting, audio: audio, receiver: receiver, onlyWithoutTranscript: onlyWithoutTranscript)
    }

    /// Nil when it can't be transcribed now; the reason is said.
    private func audioToTranscribe(_ meeting: RecentMeeting) async -> URL? {
        let dir = meeting.directory
        guard !isProcessingMeeting(dir) else { return nil }  // already queued or running
        guard !refusedUntilSettingsReadable(dir) else { return nil }
        // A quit's or a crash's leftover: its lanes finished first.
        guard await finishLeftoverBeforeTranscribing(meeting), !isProcessingMeeting(dir) else { return nil }
        guard await checkAudioToTranscribe(meeting), !isProcessingMeeting(dir) else { return nil }
        return Self.meetingAudioURL(in: dir)
    }

    private func queueOnDevice(
        _ meeting: RecentMeeting, audio: URL, receiver: SummaryReceiver?, onlyWithoutTranscript: Bool = false, reloads: Bool = true
    ) {
        let dir = meeting.directory
        let started = meeting.startedAt ?? Self.folderDate(dir) ?? Date()
        // A folder with meta.json (every meeting since `stop()` writes it)
        // keeps its own naming: `runPipeline` reads it back — its context, its
        // participants, and its title unless that is a placeholder and this
        // re-query finds an event now — and that event's facts fill a stored
        // context without calendar fields. The recovery matters for older
        // meta-less folders, which never had a stop-time lookup. The lookup
        // runs in the job (off the main actor), after the folder is marked.
        markProcessing(dir, as: .waiting, reloads: reloads)
        enqueuePipelineJob(for: dir) { [weak self] in
            guard let self else { return }
            if Self.hasTranscript(dir) {
                if onlyWithoutTranscript {
                    self.unmarkProcessing(dir)
                } else {
                    await self.runOnDeviceTranscription(of: meeting, receiver: receiver)
                }
                return
            }
            let naming = await self.recoveredCalendarNaming(title: meeting.title, startedAt: started)
            await Self.rebuildCombinedAudioIfMissing(in: dir)
            await self.runPipeline(
                audioFile: Self.meetingAudioURL(in: dir) ?? audio,
                title: naming.title,
                meetingDir: dir,
                startedAt: started,
                participants: naming.participants,
                otherAttendees: naming.otherAttendees,
                recoveredCalendar: naming.facts,
                receiver: receiver
            )
        }
    }

    /// Several, one after another. What has a transcript by then is left alone. They are marked together: every mark reads
    /// the folder and draws the list, and 50 of 600 one by one stopped the app for 11 s.
    func transcribeOnDevice(_ meetings: [RecentMeeting], receiver: SummaryReceiver) {
        Task {
            var ready: [(RecentMeeting, URL)] = []
            for meeting in meetings { if let audio = await audioToTranscribe(meeting) { ready.append((meeting, audio)) } }
            // One can be in the Trash by now.
            for (meeting, audio) in ready where !isProcessingMeeting(meeting.directory) && FileManager.default.fileExists(atPath: audio.path) {
                queueOnDevice(meeting, audio: audio, receiver: receiver, onlyWithoutTranscript: true, reloads: false)
            }
            loadRecentMeetings()
        }
    }

    nonisolated private static func hasTranscript(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript.json").path)
    }

    /// Downloads the on-device transcription model in the background at launch,
    /// resilient to the URLSession request timeout, so a recording never waits on
    /// a ~600 MB download mid-processing. Best-effort: failures are logged and
    /// swallowed (the transcribe path retries, also via a background session).
    public func prewarmTranscriptionModel() async {
        guard !DemoMode.isOn, modelDownloadProgress == nil else { return }
        modelDownloadProgress = 0
        do {
            try await LocalTranscriber.downloadModel { [weak self] frac in
                Task { @MainActor in self?.modelDownloadProgress = (frac < 1.0) ? frac : nil }
            }
        } catch {
            log.notice("prewarmTranscriptionModel failed: \(String(describing: error), privacy: .public)")
        }
        modelDownloadProgress = nil
    }

    /// The window on this meeting: "Meeting saved" on the pill, a `kleoth://meeting` link.
    func openInWindow(directory: URL) {
        loadRecentMeetings()
        let key = directory.standardizedFileURL.path
        let id = recentMeetings.first { $0.directory.standardizedFileURL.path == key }?.id
        MainWindow.shared.show(id.map { .meeting($0) } ?? .meetings)
    }

    // MARK: - Recent meetings discovery

    /// Scans the output directory for saved meetings — subdirectories with a
    /// `meta.json` (every meeting once `stop()` has finalized it) or with
    /// audio alone — and populates `recentMeetings`. "Processed" is keyed on
    /// `transcript.json`, never on `meta.json`.
    public func loadRecentMeetings() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: settings.outputDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            log.notice("loadRecentMeetings: cannot read outputDir \(self.settings.outputDir.path, privacy: .public)")
            if isFolderReadable { isFolderReadable = false }
            recentMeetings = []
            return
        }
        if !isFolderReadable { isFolderReadable = true }

        let isoParser = ISO8601DateFormatter()
        isoParser.formatOptions = [.withInternetDateTime]

        var notes: [String: String] = [:]
        let meetings: [(RecentMeeting, Date)] = entries.compactMap { dir in
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { return nil }
            let modified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let metaURL = dir.appendingPathComponent("meta.json")
            // Queued/in-flight background processing → the row spins.
            let processing = processingPaths.contains(dir.standardizedFileURL.path)
            // The cover picture and its mtime: two `stat`s per folder (three
            // for a `cover.png`). The mtime makes a redrawn cover (same URL)
            // a changed row.
            let coverURL = coverStore.imageURL(in: dir)
            let coverModified = coverURL.flatMap {
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }

            // A side that can never be read (one `stat` a lane when none).
            let key = dir.standardizedFileURL.path
            if !dismissedLaneNotes.contains(key),
               let note = Self.unusableLanesMessage(UnfinishedMeetingRecovery.unusableLanes(in: dir)) {
                notes[key] = note
            }

            if fm.fileExists(atPath: metaURL.path) {
                let metadata = loadMetadata(in: dir)
                // Prefer the logical start time; fall back to file mtime so legacy
                // meetings (no startedAt) still sort sensibly and never blank the list.
                let started = metadata.startedAt.flatMap { isoParser.date(from: $0) }
                // Prefer the real wall-clock duration from the audio file: Scribe's
                // multichannel response reports a summed (≈2×) duration, so the
                // stored cost value can overstate length. Falls back to the stored
                // value when the audio can't be probed.
                let realDur = Self.meetingAudioURL(in: dir).flatMap { cachedDuration(of: $0) }
                // meta.json never implies a transcript: `stop()` writes it for
                // every meeting, and a reverted meeting ("Remove Transcription")
                // keeps its own; both list as Untranscribed until transcribed.
                let hasTranscript = fm.fileExists(
                    atPath: dir.appendingPathComponent("transcript.json").path
                )
                let meeting = RecentMeeting(
                    title: metadata.title,
                    date: metadata.date,
                    startedAt: started,
                    directory: dir,
                    durationSecs: realDur ?? metadata.cost?.audioDurationSecs,
                    sizeBytes: sizeCache[dir.standardizedFileURL.path],
                    transcriptTier: hasTranscript ? metadata.transcriptTier : nil,
                    isProcessed: hasTranscript,
                    hasMetadata: true,
                    isTranscribing: processing,
                    hasSummary: coverStore.hasSummary(in: dir),
                    coverImageURL: coverURL,
                    coverModifiedAt: coverModified,
                    status: statusStore.load(in: dir)
                )
                return (meeting, started ?? modified)
            }

            // No meta.json but audio present: a just-stopped recording still
            // finalizing (listed with a spinner — it lands here the moment Stop
            // is pressed, until `stop()` writes its meta.json), one recorded
            // before meta.json was written at stop, or one whose finalize or
            // meta.json write failed (surfaced as transcribable so the audio
            // isn't invisible). Never the in-progress *recording* itself, whose
            // files are still being written.
            if let active = activeRecordingDir,
               dir.standardizedFileURL == active.standardizedFileURL { return nil }
            guard Self.meetingAudioURL(in: dir) != nil else { return nil }
            let started = Self.folderDate(dir)
            // No duration: this branch never probes audio (a processing folder's
            // 2-channel file may still be combining), and there's no stored value.
            let meeting = RecentMeeting(
                title: Self.recoveredTitle(for: dir, started: started),
                date: Self.dayString(started ?? modified),
                startedAt: started,
                directory: dir,
                durationSecs: nil,
                sizeBytes: sizeCache[dir.standardizedFileURL.path],
                transcriptTier: nil,
                isProcessed: false,
                hasMetadata: false,
                isTranscribing: processing,
                hasSummary: false,
                coverImageURL: coverURL,
                coverModifiedAt: coverModified,
                status: statusStore.load(in: dir)
            )
            return (meeting, started ?? modified)
        }

        recentMeetings = meetings
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        if notes != laneNotes { laneNotes = notes }
        log.notice("loadRecentMeetings: outputDir=\(self.settings.outputDir.path, privacy: .public) entries=\(entries.count, privacy: .public) meetings=\(self.recentMeetings.count, privacy: .public)")
        refreshFolderSizes()
    }

    /// Enumerates any listed folders whose size isn't cached yet — off the main
    /// actor, in one batch — then patches the visible rows in place. Deliberately
    /// does NOT re-call `loadRecentMeetings` on completion: that would re-scan
    /// the directory (and race the watcher's own reloads); merging by path into
    /// whatever rows exist now is idempotent under those races.
    private func refreshFolderSizes() {
        let missing = recentMeetings.map(\.directory).filter { dir in
            let key = dir.standardizedFileURL.path
            return sizeCache[key] == nil && !sizingPaths.contains(key)
        }
        guard !missing.isEmpty else { return }
        let jobs = missing.map { dir -> (dir: URL, path: String, epoch: Int) in
            let key = dir.standardizedFileURL.path
            sizingPaths.insert(key)
            return (dir, key, sizeEpoch[key, default: 0])
        }
        Task.detached(priority: .utility) { [weak self] in
            let sized = jobs.map { job in
                (path: job.path, epoch: job.epoch, bytes: Self.folderSizeBytes(of: job.dir))
            }
            await self?.applyFolderSizes(sized)
        }
    }

    private func applyFolderSizes(_ sized: [(path: String, epoch: Int, bytes: Int64)]) {
        var droppedStale = false
        for (path, epoch, bytes) in sized {
            sizingPaths.remove(path)
            if sizeEpoch[path, default: 0] == epoch {
                sizeCache[path] = bytes
            } else {
                droppedStale = true
            }
        }
        for index in recentMeetings.indices {
            let key = recentMeetings[index].directory.standardizedFileURL.path
            if let bytes = sizeCache[key], recentMeetings[index].sizeBytes != bytes {
                recentMeetings[index].sizeBytes = bytes
            }
        }
        // A dropped result means the folder mutated mid-walk; the reload that
        // mutation triggered ran while this walk still held the sizingPaths
        // slot, so kick off a fresh walk now that the slot is free.
        if droppedStale { refreshFolderSizes() }
    }

    /// Invalidates a folder's cached size and bumps its epoch so any size walk
    /// already in flight for it is discarded instead of re-caching the stale
    /// pre-mutation size.
    private func invalidateFolderSize(_ dir: URL) {
        let key = dir.standardizedFileURL.path
        sizeCache.removeValue(forKey: key)
        sizeEpoch[key, default: 0] += 1
    }

    /// A cover was installed, skipped or removed inside `dir`. The
    /// output-folder watcher sees only the top level, so nothing else reloads
    /// the row; the folder's size changed too.
    func coverChanged(in dir: URL) {
        invalidateFolderSize(dir)
        loadRecentMeetings()
        contentRevision &+= 1
    }

    /// Total allocated size of everything inside a meeting folder, recursively —
    /// audio, artifacts, and any archived `variants/` sets (deliberate: it's the
    /// folder's real footprint on disk). Runs off the main actor; see
    /// `refreshFolderSizes`.
    nonisolated static func folderSizeBytes(of dir: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
                total += Int64(bytes)
            }
        }
        return total
    }

    // MARK: - Helpers

    private func loadMetadata(in dir: URL) -> MeetingMetadata {
        let url = dir.appendingPathComponent("meta.json")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let data = try? Data(contentsOf: url),
           let metadata = try? decoder.decode(MeetingMetadata.self, from: data) {
            return metadata
        }
        // Fall back to a minimal record keyed off the directory name.
        return MeetingMetadata(title: dir.lastPathComponent, date: Self.isoDate())
    }

    /// `meta.json` in `dir`, or nil when absent or unreadable — never a
    /// fabricated record (`loadMetadata`'s fallback).
    private func loadMetadataIfPresent(in dir: URL) -> MeetingMetadata? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(MeetingMetadata.self, from: data)
    }

    /// Writes `meta.json` the way `MeetingStore.makeEncoder()` does (pretty,
    /// sorted keys, unescaped slashes, snake_case) — atomically. A failure is
    /// logged: the row then lists as a recovered "Recording · …" one, and a
    /// transcription rebuilds the metadata (the context is lost).
    private func writeMetadata(_ metadata: MeetingMetadata, in dir: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        do {
            try encoder.encode(metadata).write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
        } catch {
            log.error("meta.json write failed in \(dir.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Creates the per-meeting folder that audio is captured into and that the
    /// transcript is later saved into — one self-contained `meeting-…` folder.
    private func makeSessionDirectory() throws -> URL {
        let dir = MeetingStore.uniqueMeetingDirectory(in: settings.outputDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func defaultMeetingTitle() -> String {
        "Meeting \(Self.isoDate())"
    }

    /// Writes a default speaker map (e.g. mic → "You", system → "Them") into a
    /// meeting folder when none exists yet, so a fresh local two-channel
    /// transcript is labeled by source. A later rename — or a SOTA pass — reuses
    /// or overwrites it.
    private func writeDefaultSpeakerMapIfNeeded(_ names: [String: String], in dir: URL) {
        let url = dir.appendingPathComponent("speakers.json")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(SpeakerMap(names: names)) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The best available audio file co-located with a meeting (prefers the
    /// combined 2-channel capture for multi-channel STT), if any.
    ///
    /// A header-only file is skipped: a capture lane whose every write failed
    /// leaves a 28-byte `mic.m4a` that exists and holds nothing, and handing
    /// that to a transcriber is how a whole meeting became untranscribable
    /// (2026-11-16). Size, not a decode: this runs for every row of the list.
    static func meetingAudioURL(in dir: URL) -> URL? {
        let fm = FileManager.default
        for name in ["meeting.m4a", "combined.m4a", "mic.m4a", "system.m4a"] {
            let url = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > Self.headerOnlyAudioBytes { return url }
        }
        return nil
    }

    /// An `.m4a` no larger than this holds no audio: the bare `ftyp` header is
    /// 28 bytes, and a finalized file with any sound in it is kilobytes.
    static let headerOnlyAudioBytes = 512

    /// Rebuilds a missing `meeting.m4a` from the per-channel files before a
    /// transcription. Meetings recorded while the combine still gave up on an
    /// empty microphone file (before 0.5.4) have an intact `system.m4a` and no
    /// combined file; this gives them one — a silent "You" channel beside the
    /// other side — so they play and transcribe like any other. A `meeting.m4a`
    /// that is there but does not open or holds no audio (a combine cut short)
    /// counts as missing. Written beside it and renamed over it
    /// (`MeetingAudioRepair.writeCombinedFile`), so a failure never leaves a
    /// half-written file to be picked first. Off the main actor: the combine
    /// is seconds of work.
    static func rebuildCombinedAudioIfMissing(in dir: URL) async {
        let twoChannel = dir.appendingPathComponent("meeting.m4a")
        let legacy = dir.appendingPathComponent("combined.m4a")
        let mic = dir.appendingPathComponent(Recorder.micFileName)
        let system = dir.appendingPathComponent(Recorder.systemFileName)
        await Task.detached(priority: .userInitiated) {
            if Recorder.holdsAudio(twoChannel) || Recorder.holdsAudio(legacy) { return }
            guard Recorder.holdsAudio(system) || Recorder.holdsAudio(mic) else { return }
            _ = try? MeetingAudioRepair.writeCombinedFile(in: dir)
        }.value
    }

    /// Launch: rebuilds every `meeting.m4a` the combine up to 0.5.7 wrote at
    /// the microphone's rate (the other side at the wrong speed, the file up
    /// to three times the meeting) from the meeting's own `mic.m4a` and
    /// `system.m4a`, and corrects the length stored with its transcript
    /// (`MeetingAudioRepair`, `MeetingAudioLanes`).
    ///
    /// Scans each output folder ONCE: the first pass looks at every meeting
    /// (a file the new combine marked costs one attribute read; an old one,
    /// three file headers), later launches only at the meetings left pending
    /// (busy, not downloaded, a stored length not yet corrected). A meeting
    /// whose rebuild fails is remembered and not retried by the app;
    /// `recombine` still repairs it. State: `MeetingAudioRepairState` under
    /// `audioRepairStateKey`. A file that is not downloaded from a cloud
    /// folder is never opened.
    ///
    /// One meeting at a time on a utility task of its own, not the pipeline
    /// queue: a transcription asked for meanwhile never waits behind dozens of
    /// rebuilds. It waits while a meeting or a screen recording runs, and
    /// stops a rebuild already under way when one starts (the rebuild starts
    /// over afterwards): those captures write to the disk for as long as they
    /// last and lose what they cannot write. A dictation does not hold it up:
    /// seconds of one light input, while the rebuild runs at utility priority.
    /// Crash-safe and idempotent: the new file is built beside the old one and
    /// renamed over it, the lanes are only read, and a rebuilt file carries the
    /// mark. Called from `applicationDidFinishLaunching`, so never on a demo
    /// launch (no `AppDelegate`); checked here too.
    func repairCombinedAudioAtLaunch() {
        guard !DemoMode.isOn, combinedAudioRepair == nil else { return }
        let outputDir = settings.outputDir
        let stateKey = outputDir.standardizedFileURL.path
        let state = Self.audioRepairState(for: stateKey)
        combinedAudioRepair = Task { [weak self] in
            // First the meetings whose stop never finished (a quit, a crash):
            // they get their lanes and `meeting.m4a` here, so the repair below
            // finds them whole.
            await self?.recoverUnfinishedMeetings(in: outputDir)
            let (work, unavailable) = await Task.detached(priority: .utility) { () -> ([URL], [String]) in
                let folders = MeetingAudioRepair.meetingFolders(in: outputDir)
                let wanted = Set(state.foldersToCheck(all: folders.map(\.lastPathComponent)))
                let pending = Set(state.pending)
                var work: [URL] = []
                var unavailable: [String] = []
                for dir in folders where wanted.contains(dir.lastPathComponent) {
                    switch MeetingAudioRepair.triage(dir, deep: pending.contains(dir.lastPathComponent)) {
                    case .needsRepair: work.append(dir)
                    case .unavailable: unavailable.append(dir.lastPathComponent)
                    case .fine: break
                    }
                }
                return (work, unavailable)
            }.value
            guard let self else { return }
            if !work.isEmpty || !unavailable.isEmpty {
                self.log.notice("combined audio: \(work.count, privacy: .public) meeting(s) to repair, \(unavailable.count, privacy: .public) not downloaded")
            }
            var pending = Set(unavailable)
            var failed = Set(state.failed)
            for dir in work {
                switch await self.repairCombinedAudio(in: dir) {
                case .done: break
                case .deferred: pending.insert(dir.lastPathComponent)
                case .failed: failed.insert(dir.lastPathComponent)
                }
                // Kept as it goes, so a quit mid-pass never forgets a failure.
                Self.saveAudioRepairState(
                    MeetingAudioRepairState(completedPass: state.completedPass, pending: state.pending, failed: failed.sorted()),
                    for: stateKey
                )
            }
            Self.saveAudioRepairState(
                MeetingAudioRepairState(
                    completedPass: MeetingAudioRepairState.currentPass, pending: pending.sorted(), failed: failed.sorted()
                ),
                for: stateKey
            )
        }
    }

    private enum AudioRepairOutcome { case done, deferred, failed }

    // MARK: - Unfinished meetings

    /// Launch (from `repairCombinedAudioAtLaunch`'s task, so never on a demo
    /// launch): finishes every meeting whose stop never did — a quit while it
    /// recorded, a crash, a kill, a power cut (`UnfinishedMeetingRecovery`,
    /// docs/plans/2026-12-07-unfinished-meetings.md). Its lanes become
    /// `mic.m4a`/`system.m4a`, a `meta.json` is written if the stop wrote
    /// none, `meeting.m4a` is combined, and the row lists like any saved
    /// meeting. With auto-transcribe on, a meeting whose stop this finished
    /// is then queued for transcription as that stop would have queued it
    /// (once: the marker is gone after); with it off it lists as
    /// Untranscribed. A folder whose marker is locked — the recording in
    /// progress here or in another Kleoth process — is never touched.
    ///
    /// One folder at a time on a utility task, waiting while a meeting or a
    /// screen recording runs; a capture that starts stops a combine between
    /// chunks, and the folder is finished after it, as in the repair.
    private func recoverUnfinishedMeetings(in outputDir: URL) async {
        let folders = await Task.detached(priority: .utility) {
            UnfinishedMeetingRecovery.candidates(in: outputDir)
        }.value
        guard !folders.isEmpty else { return }
        log.notice("unfinished meetings: \(folders.count, privacy: .public) folder(s) to look at")
        for dir in folders {
            await recoverUnfinishedMeeting(dir)
        }
    }

    /// `UnfinishedMeetingRecovery.recover`, and whether the folder it finished
    /// lacks the microphone. File work, off the main actor.
    nonisolated private static func finishFolder(_ dir: URL) -> (result: UnfinishedMeetingRecovery.Result, microphoneLost: Bool) {
        let result = UnfinishedMeetingRecovery.recover(dir)
        guard case .recovered(let report) = result, !report.removedFolder, report.combined != .cancelled else { return (result, false) }
        return (result, UnfinishedMeetingRecovery.microphoneLost(in: dir))
    }

    /// What a pass that finished `dir` changes in what the meeting says.
    private func noteFinished(_ report: UnfinishedMeetingRecovery.Report, microphoneLost: Bool, in dir: URL) {
        if microphoneLost { recordMissingMicrophone(in: dir) }
        let hasTranscript = Self.hasTranscript(dir)
        switch SoundFinish(finishedLane: report.finishedLanes, lanesLeft: !report.lanesLeftUnfinished.isEmpty, hasTranscript: hasTranscript) {
        case .stillUnfinished:
            // Not transcribed from the other lane alone: the meeting waits for it.
            self.report(.passing(Self.audioNotFinishedYetMessage), in: dir)
        case .transcriptLacksIt:
            self.report(.soundFinishedAfterTranscript, in: dir)
        case .clearAudioFailure:
            guard !DemoMode.isOn else { break }
            try? statusStore.clearFailure([.audio], in: dir)
            refreshStatus(dir)
        case .nothing:
            break
        }
    }

    private func recoverUnfinishedMeeting(_ dir: URL) async {
        let name = dir.lastPathComponent
        let key = dir.standardizedFileURL.path
        while true {
            while isCapturingForRepair { try? await Task.sleep(for: .seconds(5)) }
            // The meeting this process records or is stopping: its marker is
            // held too, this only skips the look.
            if let active = activeRecordingDir, active.standardizedFileURL == dir.standardizedFileURL { return }
            // A Transcribe on it is finishing it (`finishLeftoverBeforeTranscribing`).
            guard !isProcessingMeeting(dir), !recoveringFolders.contains(key) else { return }
            recoveringFolders.insert(key)
            let work = Task.detached(priority: .utility) { Self.finishFolder(dir) }
            // A capture that starts meanwhile stops the combine between chunks.
            let watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if self?.isCapturingForRepair ?? true { work.cancel(); return }
                }
            }
            let (result, microphoneLost) = await work.value
            watcher.cancel()
            recoveringFolders.remove(key)

            switch result {
            case .notUnfinished:
                return
            case .beingRecorded:
                log.notice("unfinished meetings: \(name, privacy: .public) is being recorded; left alone")
                return
            case .otherMac:
                log.notice("unfinished meetings: \(name, privacy: .public) was recorded on another Mac; left alone")
                return
            case .recovered(let report):
                logRecovery(report)
                if case .cancelled = report.combined {
                    log.notice("unfinished meetings: \(name, privacy: .public) stopped for a capture; finished after it")
                    continue
                }
                guard !report.removedFolder else { return }
                refreshRepairedRow(dir)
                let transcribed = Self.hasTranscript(dir)
                if !report.lanesLeftUnfinished.isEmpty {
                    // Never transcribed from the other lane alone (0.7.1 did):
                    // the meeting waits, and says why on its row.
                    log.error("unfinished meetings: \(name, privacy: .public) \(report.lanesLeftUnfinished.joined(separator: ", "), privacy: .public) still unfinished; held until a later launch finishes it")
                }
                noteFinished(report, microphoneLost: microphoneLost, in: dir)
                // A side that can never be read: renamed, nothing waits for
                // it, the meeting goes on and says which side is missing.
                if let note = Self.unusableLanesMessage(report.lanesUnusable), !dismissedLaneNotes.contains(key) {
                    laneNotes[key] = note
                }
                let handOff = UnfinishedMeeting.handOff(
                    markerFound: report.markerFound, wroteMetadata: report.wroteMetadata,
                    finishedLanes: report.finishedLanes, lanesLeftUnfinished: !report.lanesLeftUnfinished.isEmpty,
                    autoTranscribe: settings.autoTranscribe,
                    alreadyHandedOff: { Self.wasHandedOff(UnfinishedMeeting.handOffRecord(path: key, kind: $0)) },
                    hasTranscript: transcribed
                )
                guard handOff != .none, Self.meetingAudioURL(in: dir) != nil else { return }
                guard let meeting = recentMeetings.first(where: { $0.directory.standardizedFileURL == dir.standardizedFileURL }) else {
                    log.error("unfinished meetings: \(name, privacy: .public) not in the list; left Untranscribed")
                    return
                }
                // Recorded BEFORE the hand-off: a quit or a crash in it never
                // hands the meeting over again at the next launch.
                Self.recordHandOff(UnfinishedMeeting.handOffRecord(path: key, kind: handOff))
                if handOff == .transcribeAgain, transcribed {
                    // Its transcript was made without the lane finished here.
                    log.notice("unfinished meetings: \(name, privacy: .public) transcribed again on device (a lane was finished after its transcript)")
                    await transcribeOnDevice(meeting)
                } else if handOff == .transcribeAgain {
                    // The first hand-off's transcript never came; one more.
                    log.notice("unfinished meetings: \(name, privacy: .public) queued again (a lane was finished after a hand-off that made no transcript)")
                    await transcribeOnDevice(meeting, onlyWithoutTranscript: true)
                } else {
                    log.notice("unfinished meetings: \(name, privacy: .public) queued for transcription (auto-transcribe)")
                    await transcribeOnDevice(meeting, onlyWithoutTranscript: true)
                }
                return
            }
        }
    }

    /// What the pass did to one folder, in the log (lane outcomes, damage,
    /// the combine): names and counts only.
    private func logRecovery(_ report: UnfinishedMeetingRecovery.Report) {
        let name = report.folder
        if report.removedFolder {
            log.notice("unfinished meetings: \(name, privacy: .public) held no audio; removed")
            return
        }
        for (lane, outcome) in report.lanes.sorted(by: { $0.key < $1.key }) {
            switch outcome {
            case .finished(_, let frames):
                log.notice("unfinished meetings: \(name, privacy: .public) \(lane, privacy: .public) rebuilt, \(frames, privacy: .public) frames")
            case .finishedWithLoss(_, let frames, let skipped, let keptAs):
                log.error("unfinished meetings: \(name, privacy: .public) \(lane, privacy: .public) rebuilt with loss: \(skipped, privacy: .public) damaged bytes skipped, \(frames, privacy: .public) frames kept, the source kept as \(keptAs, privacy: .public)")
            case .unreadable(let reason):
                log.error("unfinished meetings: \(name, privacy: .public) \(lane, privacy: .public) unreadable, kept: \(reason, privacy: .public)")
            case .unusable(let reason, let keptAs):
                log.error("unfinished meetings: \(name, privacy: .public) \(lane, privacy: .public) can never be read: \(reason, privacy: .public); kept as \(keptAs, privacy: .public), the meeting goes on without it")
            case .empty, .missing:
                break
            }
        }
        for (lane, kept) in report.keptAside.sorted(by: { $0.key < $1.key }) {
            log.notice("unfinished meetings: \(name, privacy: .public) \(lane, privacy: .public) kept as it is; its in-flight file could not be compared with it and is kept as \(kept, privacy: .public)")
        }
        if case .failed(let reason) = report.combined {
            log.error("unfinished meetings: \(name, privacy: .public) meeting.m4a not combined: \(reason, privacy: .public)")
        }
        if case .cancelled = report.combined { return }
        log.notice("unfinished meetings: \(name, privacy: .public) finished (marker found: \(report.markerFound, privacy: .public), meta.json written: \(report.wroteMetadata, privacy: .public), marker removed: \(report.markerRemoved, privacy: .public))")
    }

    /// Whether the pass (or a leftover's Transcribe) has handed the folder
    /// at `path` to transcription before (`unfinishedHandOffKey`).
    private static func wasHandedOff(_ path: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: unfinishedHandOffKey) ?? []).contains(path)
    }

    /// Remembers the hand-off of the folder at `path`, and forgets folders
    /// that are gone.
    private static func recordHandOff(_ entry: String) {
        let fm = FileManager.default
        // An entry is a folder path, or one with `#again` after it
        // (`handOffRecord`); a folder's own `#` stays part of its path.
        var entries = (UserDefaults.standard.stringArray(forKey: unfinishedHandOffKey) ?? []).filter {
            fm.fileExists(atPath: UnfinishedMeeting.handOffRecordPath($0))
        }
        if !entries.contains(entry) { entries.append(entry) }
        UserDefaults.standard.set(entries, forKey: unfinishedHandOffKey)
    }

    /// A lane's in-flight file is still in the meeting folder (it could not
    /// be finished, or the pass has not reached it): its audio is not in
    /// `mic.m4a`/`system.m4a` yet.
    nonisolated static func hasUnfinishedLane(_ dir: URL) -> Bool {
        UnfinishedMeeting.laneFileNames.contains { name in
            let url = CaptureLaneFile.inFlightURL(forLane: dir.appendingPathComponent(name))
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            return size > 0
        }
    }

    /// The meeting's message while a lane is left unfinished: never "No audio
    /// found" (0.7.1 said that), never a transcript of the other lane alone.
    static let audioNotFinishedYetMessage =
        "This meeting's audio could not be finished yet. It is kept in the meeting folder, and Kleoth tries again the next time it opens."

    /// Before a Transcribe on `meeting`: a leftover of a stop that never
    /// finished (a quit, a crash) which the launch pass has not reached gets
    /// its lanes finished and its `meeting.m4a` combined first — never "No
    /// audio found". Waits while the pass is at the folder. Returns false
    /// (and says why on the meeting) when it can't be transcribed now: it is
    /// still being recorded, by this Mac or another one.
    private func finishLeftoverBeforeTranscribing(_ meeting: RecentMeeting) async -> Bool {
        let dir = meeting.directory
        let key = dir.standardizedFileURL.path
        if let active = activeRecordingDir, active.standardizedFileURL == dir.standardizedFileURL {
            report(.passing("This meeting is still being recorded."), in: dir)
            return false
        }
        while recoveringFolders.contains(key) { try? await Task.sleep(for: .milliseconds(250)) }
        guard await Task.detached(priority: .userInitiated, operation: { UnfinishedMeetingRecovery.isCandidate(dir) }).value,
              !recoveringFolders.contains(key) else { return true }
        recoveringFolders.insert(key)
        markProcessing(dir, as: .saving)   // the row spins while its audio is finished
        statusMessage = "Finishing the audio of \"\(meeting.title)\"…"
        let (result, microphoneLost) = await Task.detached(priority: .userInitiated) { Self.finishFolder(dir) }.value
        recoveringFolders.remove(key)
        unmarkProcessing(dir)
        switch result {
        case .notUnfinished:
            return true
        case .beingRecorded:
            report(
                .passing("This meeting's audio was written less than a minute ago, or it is still being recorded. Try again in a minute."),
                in: dir
            )
            return false
        case .otherMac:
            report(.passing("This meeting is being recorded on another Mac, or was left unfinished there. Open Kleoth on that Mac to finish it."), in: dir)
            return false
        case .recovered(let finished):
            logRecovery(finished)
            if finished.removedFolder {
                report(.passing("This meeting held no audio."), in: nil)
                loadRecentMeetings()
                return false
            }
            refreshRepairedRow(dir)
            noteFinished(finished, microphoneLost: microphoneLost, in: dir)
            guard finished.lanesLeftUnfinished.isEmpty else { return false }
            // Transcribed now, by hand: the pass never hands it on again.
            Self.recordHandOff(key)
            Self.recordHandOff(UnfinishedMeeting.handOffRecord(path: key, kind: .transcribeAgain))
            return true
        }
    }

    /// Whether the meeting's only audio is what a recording cut before 0.7.1
    /// left: `.m4a` files whose index was never written (`MPEG4Index`), which
    /// no transcriber can open, and no file that plays.
    nonisolated static func isInterruptedBefore071(_ dir: URL) -> Bool {
        let files = ["meeting.m4a", "combined.m4a", Recorder.micFileName, Recorder.systemFileName]
            .map { dir.appendingPathComponent($0) }
        guard files.contains(where: { MPEG4Index.state(of: $0) == .missing }) else { return false }
        return !files.contains(where: Recorder.holdsAudio)
    }

    /// The meeting's audio can be transcribed; otherwise says why on it
    /// ("No audio found", or a recording interrupted before 0.7.1) and
    /// returns false.
    private func checkAudioToTranscribe(_ meeting: RecentMeeting) async -> Bool {
        let dir = meeting.directory
        let (unfinished, interrupted) = await Task.detached(priority: .userInitiated) {
            (Self.hasUnfinishedLane(dir), Self.isInterruptedBefore071(dir))
        }.value
        if unfinished {
            // Held: a transcript of the other lane alone would miss a side.
            report(.passing(Self.audioNotFinishedYetMessage), in: dir)
            return false
        }
        if interrupted {
            report(.passing(UnfinishedMeeting.interruptedBefore071Message), in: dir)
            return false
        }
        guard Self.meetingAudioURL(in: dir) != nil else {
            report(.passing("No audio found for \"\(meeting.title)\" to transcribe."), in: dir)
            return false
        }
        return true
    }

    /// A meeting or a screen recording is capturing: the repair waits.
    private var isCapturingForRepair: Bool {
        isRecording || (ScreenRecordingController.shared?.isActive ?? false)
    }

    /// One meeting of the launch repair. The audio is rebuilt off the main
    /// actor; the stored lengths are rewritten back on it, where every other
    /// writer of `meta.json` runs, and only while no run owns the folder (a
    /// Summarize that started meanwhile would write its own `meta.json` over
    /// ours; the folder stays pending for the next launch).
    private func repairCombinedAudio(in dir: URL) async -> AudioRepairOutcome {
        let name = dir.lastPathComponent
        while true {
            while isCapturingForRepair { try? await Task.sleep(for: .seconds(5)) }
            guard !isProcessingMeeting(dir) else {
                log.notice("combined audio: \(name, privacy: .public) is busy; left for the next launch")
                return .deferred
            }
            let work = Task.detached(priority: .utility) { () -> (Result<MeetingAudioRepair.Rebuild?, any Error>, MeetingAudioLanes) in
                (Result { try MeetingAudioRepair.rebuildCombinedFile(in: dir) }, MeetingAudioRepair.lanes(in: dir))
            }
            // A capture that starts meanwhile stops the rebuild between chunks.
            let watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if self?.isCapturingForRepair ?? true { work.cancel(); return }
                }
            }
            let (outcome, lanes) = await work.value
            watcher.cancel()

            switch outcome {
            case .success(let rebuild?):
                log.notice("combined audio: rebuilt \(name, privacy: .public), \(rebuild.before ?? -1, privacy: .public) s → \(rebuild.after, privacy: .public) s")
            case .success(nil):
                break
            case .failure(let error) where error is CancellationError:
                log.notice("combined audio: \(name, privacy: .public) stopped for a capture; starts over after it")
                continue
            case .failure(let error) where error as? MeetingAudioRepair.RepairError == .notDownloaded:
                return .deferred
            case .failure(let error):
                log.error("combined audio: \(name, privacy: .public) not rebuilt: \(error.localizedDescription, privacy: .public)")
                refreshRepairedRow(dir)
                return .failed
            }

            var result = AudioRepairOutcome.done
            if isProcessingMeeting(dir) {
                result = .deferred
            } else {
                do {
                    let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
                    let rewritten = try store.correctStoredAudioDurations(in: dir, lanes: lanes)
                    if !rewritten.isEmpty {
                        log.notice("combined audio: corrected the stored length in \(rewritten.count, privacy: .public) file(s) of \(name, privacy: .public)")
                    }
                } catch {
                    log.error("combined audio: \(name, privacy: .public) stored length not corrected: \(error.localizedDescription, privacy: .public)")
                    result = .deferred
                }
            }
            refreshRepairedRow(dir)
            return result
        }
    }

    /// The row and an open meeting page show the rebuilt file: its length,
    /// its size, and the player reloads it (`MeetingPlayer`).
    private func refreshRepairedRow(_ dir: URL) {
        let folder = dir.standardizedFileURL
        for key in durationCache.keys where URL(fileURLWithPath: key).deletingLastPathComponent().standardizedFileURL == folder {
            durationCache.removeValue(forKey: key)
        }
        invalidateFolderSize(dir)
        loadRecentMeetings()
        contentRevision &+= 1
    }

    /// UserDefaults key of the launch repair's state: a JSON object, output
    /// folder path → `MeetingAudioRepairState`.
    static let audioRepairStateKey = "dev.kleoth.meetingAudioRepair"

    private static func audioRepairState(for folder: String) -> MeetingAudioRepairState {
        guard let data = UserDefaults.standard.data(forKey: audioRepairStateKey),
              let all = try? JSONDecoder().decode([String: MeetingAudioRepairState].self, from: data) else {
            return MeetingAudioRepairState()
        }
        return all[folder] ?? MeetingAudioRepairState()
    }

    private static func saveAudioRepairState(_ state: MeetingAudioRepairState, for folder: String) {
        var all = (UserDefaults.standard.data(forKey: audioRepairStateKey))
            .flatMap { try? JSONDecoder().decode([String: MeetingAudioRepairState].self, from: $0) } ?? [:]
        all[folder] = state
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: audioRepairStateKey)
        }
    }

    /// Whether a meeting folder holds a combined 2-channel capture (so Scribe can
    /// diarize by channel for free).
    static func isTwoChannelCapture(in dir: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: dir.appendingPathComponent("meeting.m4a").path)
            || fm.fileExists(atPath: dir.appendingPathComponent("combined.m4a").path)
    }

    private static func isoDate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func isoDateTime(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// "yyyy-MM-dd" for a date (the meeting's calendar day).
    static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Parses the start time encoded in a `meeting-yyyy-MM-dd-HHmmss[-n]` folder name.
    static func folderDate(_ dir: URL) -> Date? {
        let name = dir.lastPathComponent
        guard name.hasPrefix("meeting-") else { return nil }
        let stamp = String(name.dropFirst("meeting-".count).prefix(17)) // yyyy-MM-dd-HHmmss
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: stamp)
    }

    /// A display title for a recovered (audio-only) recording.
    static func recoveredTitle(for dir: URL, started: Date?) -> String {
        guard let started else { return "Recording · \(dir.lastPathComponent)" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, HH:mm"
        return "Recording · \(formatter.string(from: started))"
    }

    // MARK: - Output directory watch

    /// Starts (or restarts) a lightweight watch on the output directory so the
    /// meeting list stays current when meetings appear from the CLI or another
    /// instance — fixing the "stale, launch-time snapshot" that left the list
    /// empty even though valid meetings existed on disk.
    private func startWatchingOutputDir() {
        outputDirWatcher?.cancel()
        outputDirWatcher = nil

        let dir = settings.outputDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else {
            log.notice("startWatchingOutputDir: cannot open \(dir.path, privacy: .public)")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        source.setCancelHandler { close(fd) }
        outputDirWatcher = source
        source.resume()
    }

    /// Coalesces a burst of file-system events into a single reload ~0.3s after
    /// the last event (one save writes several files), so the directory isn't
    /// re-scanned and re-probed many times in quick succession.
    private func scheduleReload() {
        pendingReload?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.loadRecentMeetings() }
        }
        pendingReload = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    /// The wall-clock duration of a meeting audio file, probed once and cached by
    /// path (the audio for a folder is immutable once written).
    private func cachedDuration(of url: URL) -> Double? {
        if let hit = durationCache[url.path] { return hit }
        guard let dur = AudioProbe.durationSeconds(of: url) else { return nil }
        durationCache[url.path] = dur
        return dur
    }
}
