import AppKit
import SwiftUI
import KeyboardShortcuts
import KleothCore

/// Global hotkey names. The user binds these in Settings; the handler is
/// registered in `AppDelegate`.
extension KeyboardShortcuts.Name {
    static let toggleRecording = Self("toggleRecording")
}

/// Manages the app's activation policy so this menu-bar agent (`LSUIElement`,
/// i.e. `.accessory`) temporarily becomes a regular app — gaining a Dock icon and
/// an entry in the ⌘-Tab application switcher — while it has a real window open
/// (Kleoth, Settings), then drops back to a pure menu-bar agent once the last
/// one closes.
///
/// Without this, an `.accessory` app's windows don't appear in ⌘-Tab, so the
/// the window can't be tabbed to or treated like a normal window.
///
/// The down-transition is computed from the *live* window list rather than a
/// reference count, so it self-heals (no leak if a close event is missed) and
/// handles overlapping windows correctly: closing one while Settings is still
/// open keeps the app regular. Main-actor isolated — every `NSApp` policy change
/// happens on the main thread.
@MainActor
final class AppActivation {
    static let shared = AppActivation()

    /// Call when a managed window (Kleoth, Settings) appears: become a regular,
    /// ⌘-Tab-able app and bring it forward.
    func windowOpened() {
        // A demo launch films its window from behind the user's; it never
        // takes focus or a Dock icon.
        guard !DemoMode.isOn else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Call when a managed window disappears: revert to a pure menu-bar agent only
    /// once no real (titled) content window remains visible. Deferred to the next
    /// runloop tick so the closing window has already left the visible set; the
    /// menu-bar popover and status item are borderless, so they don't count.
    func windowClosed() {
        guard !DemoMode.isOn else { return }
        DispatchQueue.main.async {
            let hasContentWindow = NSApp.windows.contains {
                $0.isVisible && $0.styleMask.contains(.titled)
            }
            if !hasContentWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

/// AppKit delegate for the menu-bar agent. Handles the entry points that a
/// pure SwiftUI `App` can't cleanly own for an `LSUIElement` app: inbound
/// `kleoth://` URLs and the global record/stop hotkey (both funnel into the
/// shared `RecordingController.handle(_:)` so every surface runs one code
/// path), plus the dictation controller's launch / trust-refresh / terminate
/// hooks.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        KeyboardShortcuts.onKeyUp(for: .toggleRecording) {
            Task { @MainActor in RecordingController.shared?.handle(.toggle) }
        }

        // The launch work below that needs the user's settings — the meetings
        // folder's sweeps and repairs, dictation's hotkey — waits until the
        // settings item is read (`SettingsAccess.whenAvailable`: now, if it
        // already was), never runs on the withheld ones. The read itself was
        // started off the main thread by `KleothMain`, before this.
        //
        // Dictation (fn+shift). `AppDelegate` is a plain `NSObject` and
        // `DictationController` is `@MainActor`; both delegate callbacks arrive
        // on the main thread, so assume — never hop — so the hotkey monitor is
        // installed before the first chord can arrive.
        MainActor.assumeIsolated {
            SettingsAccess.shared.whenAvailable { DictationController.shared?.startIfEnabled() }
        }

        // Screen recording: read the current Screen Recording grant now; sweep
        // any `*.recording.mp4` left by a crash or a `kill` (neither terminate
        // delegate runs for those) once the folder is known.
        MainActor.assumeIsolated {
            ScreenRecordingController.shared?.refreshPermission()
            SettingsAccess.shared.whenAvailable { ScreenRecordingController.shared?.startIfNeeded() }
        }

        // Meetings in the pill: the bridge that puts the meeting bar up for
        // every meeting, whoever started it (design §3.1.3). After both
        // controllers exist; never on a demo launch (which has no delegate).
        MainActor.assumeIsolated { MeetingPillBridge.install() }
        // The running call, for the window and the menu bar.
        MainActor.assumeIsolated {
            guard let recording = RecordingController.shared else { return }
            LiveCalls.shared.follow(recording)
            if let screen = ScreenRecordingController.shared { MenuBarWork.shared.follow(recording, screen) }
        }
        // Call detection (phase 2): the mic watcher while detection is on or a
        // meeting records, the offers and the stop suggestion, the context
        // every meeting gets. After the bridge (a prompt's answers go through
        // it); created here if `KleothApp` has not made it yet.
        MainActor.assumeIsolated { MeetingDetectionController.sharedInstance().start() }
        // Meeting covers: sweep temp files a kill left in meeting folders.
        MainActor.assumeIsolated {
            SettingsAccess.shared.whenAvailable { CoverController.shared?.sweepTemporaryFilesAtLaunch() }
        }
        // Meetings combined by 0.5.7 or earlier with a microphone not at 48 kHz:
        // rebuild their `meeting.m4a` from the intact lanes, in the background;
        // then finish the meetings a quit, crash or kill left unfinished (their
        // hand-off to transcription follows the user's auto-transcribe).
        MainActor.assumeIsolated {
            SettingsAccess.shared.whenAvailable { RecordingController.shared?.repairCombinedAudioAtLaunch() }
        }
        // In-app updates: Sparkle's daily check from here on (never on a demo launch, which has
        // no delegate; the controller refuses in demo mode too). Created here if `KleothApp`
        // has not made it yet.
        MainActor.assumeIsolated { UpdaterController.sharedInstance().start() }
        // "Check that" (live-check design): its hotkey, only while the feature is on,
        // and the meeting follower. After the recording controller exists.
        MainActor.assumeIsolated { LiveCheckController.sharedInstance().start() }
        // After a meeting: read every meeting's actions.json off the main actor,
        // mark failures, resume waiting retries. After the recording controller
        // exists, and once the settings are read: until then every action reads
        // as off, and the folder may not be the user's.
        MainActor.assumeIsolated {
            SettingsAccess.shared.whenAvailable { AfterMeetingController.sharedInstance().start() }
        }
        // The kleoth tool AI apps start (Settings → AI and Keys): out of quarantine, which the user
        // lifted for the app by opening it (meetings-MCP design §10).
        BundledTool.releaseQuarantine()

        // Neither Accessibility trust nor Screen Recording has a change
        // notification: re-check whenever the user comes back from System
        // Settings, so a fresh grant installs the monitors without a relaunch
        // (Screen Recording still needs one — the row says so).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DictationController.shared?.refreshTrust()
                ScreenRecordingController.shared?.refreshPermission()
                // Same idea for the AI providers: a CLI sign-in or a server
                // started while Kleoth was in the background should show up on
                // return. The detector's cache has to go first — at a 600 s TTL
                // a re-read alone would keep reporting the old verdict for ten
                // minutes (`ProviderDetector.refresh()` names didBecomeActive
                // as one of its three drop triggers).
                if let controller = RecordingController.shared {
                    controller.writeWaitingTitles()
                    Task {
                        await AppConfig.detector.refresh()
                        await controller.refreshProviderStatus()
                    }
                }
            }
        }
    }

    /// The captures in flight are what is worth delaying quit for, and the
    /// quit waits for each (`TerminationJoin`): a screen recording's
    /// `finishWriting` (an unfinalized file is debris the launch sweep has to
    /// rescue), and a meeting's stop — its lanes closed and `meta.json`
    /// written before this returns, its `.m4a` files finished and combined
    /// in the wait (unfinished-meetings design). Returns `.terminateLater`
    /// and replies once both are done, or after their budgets (5 s each,
    /// side by side), whichever comes first.
    ///
    /// Reached by ⌘Q, the popover's Quit, logout, restart, shut down and
    /// Apple-Event quit. NOT by `kill -TERM`/`-9` or a crash: AppKit installs
    /// no SIGTERM handler, so the process dies before any delegate runs; the
    /// fragmented screen file and the meeting lanes' ADTS files (finished by
    /// the next launch) are the safety nets.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Synchronous, like `applicationWillTerminate`: a `Task` hop may never
        // run once the app is on its way out. Each controller replies on a
        // later main-queue turn, after this has returned `.terminateLater`.
        let waiting = MainActor.assumeIsolated { () -> Bool in
            let join = TerminationJoin { NSApp.reply(toApplicationShouldTerminate: true) }
            let screenSaved = join.expect()
            if ScreenRecordingController.shared?.beginTerminationStop(completion: screenSaved) != true {
                screenSaved()
            }
            let meetingSaved = join.expect()
            if RecordingController.shared?.beginTerminationStop(completion: meetingSaved) != true {
                meetingSaved()
            }
            return join.arm()
        }
        return waiting ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // NOT `Task { @MainActor in … }`: the process may exit before a hop runs.
        // Synchronous: drops any live dictation, deletes its temp clips, removes
        // the NSEvent monitors.
        MainActor.assumeIsolated { DictationController.shared?.shutdown() }
        // After a meeting: stops a running command's whole process group (its round
        // stays pending for the next launch) and deletes a Test's sample folder.
        MainActor.assumeIsolated { AfterMeetingController.shared?.shutdown() }
        // A title in a field, and one that waited for a job this quit ends.
        MainActor.assumeIsolated { MainWindow.shared.saveTitlesAtQuit() }
        // Settings writes run on their own queue: a change made just before
        // the quit reaches the item (bounded: a Keychain that waits can't
        // hold the quit).
        Keychain.flushWrites()
    }

    /// Routes `kleoth://record`, `kleoth://stop`, `kleoth://toggle`,
    /// `kleoth://summarize-latest`, and `kleoth://meeting/<id>` (opens the window on
    /// that meeting: the link in a reminder, a note or a webhook's body).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "kleoth" {
            if url.host == AfterMeetingLink.host {
                MainActor.assumeIsolated { Self.openMeeting(url) }
                continue
            }
            let verb = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let command = RecordingController.Command(rawValue: verb) else {
                NSLog("Kleoth: ignoring unknown URL command '\(verb)'")
                continue
            }
            Task { @MainActor in RecordingController.shared?.handle(command) }
        }
    }

    /// `kleoth://meeting/<id>`: a plain folder name directly in the meetings
    /// folder, or nothing happens (a link can never reach another folder).
    @MainActor private static func openMeeting(_ url: URL) {
        guard let id = AfterMeetingLink.meetingId(from: url), let controller = RecordingController.shared else {
            NSLog("Kleoth: ignoring a meeting link that names no meeting")
            return
        }
        let directory = controller.settings.outputDir.appendingPathComponent(id, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSLog("Kleoth: no meeting folder for that link")
            return
        }
        controller.openInWindow(directory: directory)
    }
}
