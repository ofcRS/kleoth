import AppKit
import KleothCore
import os

/// Whether Kleoth can use its settings, and the one way they are read
/// (design `docs/plans/2026-12-09-settings-unavailable.md`).
///
/// The settings item is read once per launch, OFF the main thread: the read
/// blocks for as long as macOS's "allow access" prompt waits for an answer
/// (after every update of a self-signed build), and on the main thread that
/// froze the app for hours on a Mac nobody was looking at. Until it gets
/// through, the app runs on `AppConfig`'s withheld settings (config.json,
/// every automatic feature off), Settings and the popover say so, and every
/// write is refused (`Keychain`).
///
/// An unavailable read is tried again from the "Allow Access…" button, and
/// — unless the user denied the prompt — when the Mac wakes or its screen
/// unlocks and when Kleoth becomes active (`SettingsReadRetry`: never while
/// a read is in flight, never twice in `quietSeconds` on activation; after
/// Deny only the button; an item that can't be decoded never). The read
/// that gets through reloads every controller at once
/// (`SettingsReload`), then runs the launch work that waited for it
/// (`whenAvailable`). Once read, the settings stay read for the launch.
@MainActor
final class SettingsAccess: ObservableObject {
    static let shared = SettingsAccess()

    @Published private(set) var availability: SettingsAvailability
    /// A read is in flight: macOS's prompt may be on screen.
    @Published private(set) var isReading = false
    /// The status of a write the Keychain refused, until a later write gets
    /// through: Settings and the popover say "Your last change wasn't saved"
    /// with Try Again. The change is in memory, not in the item (lost at a
    /// relaunch unless a write gets through first).
    @Published private(set) var writeFailure: Int32?

    var isAvailable: Bool { availability.isAvailable }

    private var lastAttemptEnded: Date?
    private var started = false
    private var waiting: [@MainActor () -> Void] = []
    private let queue = DispatchQueue(label: "dev.kleoth.settings-read", qos: .userInitiated)
    private let log = Logger(subsystem: "dev.kleoth", category: "Settings")

    private init() {
        availability = Keychain.availability
    }

    /// The launch read, started by `KleothMain` before the first window, and
    /// the automatic retries. Never on a demo launch (its seed is read).
    func start() {
        guard !started, !DemoMode.isOn else { return }
        started = true
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SettingsAccess.shared.read(.wake) }
        }
        // A Mac that wakes to a locked screen refuses the prompt
        // (-25308) until it is unlocked.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SettingsAccess.shared.read(.wake) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SettingsAccess.shared.read(.becameActive) }
        }
        read(.launch)
    }

    /// "Allow Access…": read again, which shows macOS's prompt again.
    func retry() {
        read(.button)
    }

    /// "Try Again" on "Your last change wasn't saved": writes once more. The
    /// message stays until a write gets through (`writeRecovered`).
    func retryWrite() {
        Keychain.retryWrites()
    }

    /// From the write queue (via the main queue): a write the Keychain refused.
    func writeFailed(status: Int32) {
        writeFailure = status
    }

    /// From the write queue (via the main queue): the item holds every change again.
    func writeRecovered() {
        writeFailure = nil
    }

    /// What Settings shows in a demo run. Nothing is read or written.
    func showInDemo(_ availability: SettingsAvailability) {
        guard DemoMode.isOn else { return }
        self.availability = availability
    }

    /// Runs `work` once the settings are read: now if they are, else right
    /// after the read that gets through (after every controller reloaded).
    /// Launch work that needs the user's settings — the meetings folder's
    /// sweeps and repairs, dictation's hotkey, after-meeting retries — waits
    /// here instead of running on the withheld ones.
    func whenAvailable(_ work: @escaping @MainActor () -> Void) {
        if isAvailable {
            work()
        } else {
            waiting.append(work)
        }
    }

    private func read(_ trigger: SettingsReadRetry.Trigger) {
        guard SettingsReadRetry.shouldRead(
            trigger, availability: availability, isReading: isReading,
            lastAttemptEnded: lastAttemptEnded, now: Date()
        ) else { return }
        isReading = true
        log.notice("settings read: start (\(trigger.rawValue, privacy: .public))")
        queue.async {
            // Blocks while the prompt waits for an answer; never the main
            // thread. Installs nothing: what it found becomes current in
            // `finish`, on the main thread.
            let outcome = Keychain.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SettingsAccess.shared.finish(outcome) }
            }
        }
    }

    /// The read's outcome becomes current here, on the main thread, right
    /// before every controller reloads: no moment where the gates say "read"
    /// while the controllers still hold the withheld settings.
    private func finish(_ outcome: SettingsReadOutcome) {
        isReading = false
        lastAttemptEnded = Date()
        let wasAvailable = availability.isAvailable
        let result = Keychain.install(outcome)
        availability = result
        guard result.isAvailable, !wasAvailable else { return }
        // The folder a later unreadable launch records into: written on
        // every read that gets through, whichever controllers exist yet.
        AppConfig.rememberOutputDir(AppConfig.settings().outputDir)
        SettingsReload.apply()
        let work = waiting
        waiting = []
        for job in work { job() }
    }
}

/// The one reload path (design §C): everything that holds a setting reads
/// it again at once, when the read that gets through lands — the launch's,
/// or one after an unavailable read. Each controller's own re-read; nothing
/// else in the app caches a setting.
@MainActor
enum SettingsReload {
    static func apply() {
        // First: providers, consent and onboarding, the meetings folder (and
        // the folder later readers take from `AppConfig`).
        RecordingController.shared?.settingsReloaded()
        DictationController.shared?.settingsReloaded()
        MeetingDetectionController.shared?.settingsReloaded()
        ScreenRecordingController.shared?.settingsReloaded()
        CoverController.shared?.settingsChanged()
        // Check that's hotkey; it also refreshes "Your agent"'s connection.
        LiveCheckController.shared?.reload()
        AfterMeetingController.shared?.reload()
    }
}
