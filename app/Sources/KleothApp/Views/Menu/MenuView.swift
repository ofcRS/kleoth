import AppKit
import KleothCore
import SwiftUI

/// The menu bar window: start one of three jobs or stop it, one notice, what is next, what was last. Its height is never animated: the
/// window follows a frame late, and cuts the content meanwhile.
struct MenuView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screen: ScreenRecordingController
    @ObservedObject private var model = MenuModel.shared
    @Environment(\.dismiss) private var dismiss

    /// Dismissed with Not now or answered; the welcome window and Permissions set it too.
    static let calendarSuggestionKey = "dev.kleoth.calendar.suggestionDismissed"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if controller.isRecording { MenuMeeting(since: controller.recordingSince) { model.stopMeeting { Task { await controller.stop() } } } }
            if screen.isRecordingNow { MenuScreen(since: screen.since) { model.stopScreen { screen.stop() } } }
            if !isRecording && !controller.consentAcknowledged { ConsentView() }
            MenuNotices(isRecording: isRecording)
            if !(controller.isRecording && screen.isRecordingNow) {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                    if !controller.isRecording { start }
                    if !screen.isRecordingNow { others }
                    if let failure = controller.startFailure { StartFailureLine(failure) }
                    if let failure = screen.lastFailure { StartFailureLine(failure) }
                }
            }
            if !isRecording { MenuNextRows() }
            Divider()
            MenuLatestRows(isRecording: isRecording)
            Divider()
            MenuLastLine()
        }
        .padding([.top, .horizontal], KleothMetrics.spacingL)
        // The window's corners are round.
        .padding(.bottom, KleothMetrics.spacingL)
        .frame(width: 340)
        .background(MenuWindowHook())
        .onAppear {
            controller.loadRecentMeetings()
            screen.reloadRecordings()
            model.opened(dictation)
            // Access can change in System Settings while Kleoth runs; without it this is empty.
            Task { await controller.refreshUpcomingEvents() }
        }
        .onDisappear { model.menuClosed() }
    }

    private var isRecording: Bool { controller.isRecording || screen.isRecordingNow }

    @ViewBuilder private var start: some View {
        Button { model.start { Task { await controller.start() } } } label: {
            Label(MenuText.recordMeeting, systemImage: "person.2.wave.2").frame(maxWidth: .infinity)
        }
        .kleothProminentButton()
        .controlSize(.extraLarge)
        // The question stands above. While the screen records it doesn't, and the start asks in a window.
        .disabled(!controller.consentAcknowledged && !isRecording)
        if let progress = controller.modelDownloadProgress {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                ProgressView(value: progress).controlSize(.small)
                Text("Downloading transcription model… \(Int(progress * 100))%")
                    .font(KleothFont.small)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canDictate: Bool { model.demo?.canDictate ?? (dictation.isEnabled && Keychain.isAvailable) }

    private var others: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            if !controller.isRecording { dictate }
            Button { model.start { screen.start(from: .popover) } } label: {
                Label(screen.machineState == .saving ? MenuText.saving : MenuText.recordScreen, systemImage: "rectangle.dashed.badge.record")
                    .frame(maxWidth: .infinity)
            }
            .disabled(screen.machineState == .saving)
        }
        .controlSize(.large)
    }

    private var dictate: some View {
        Button {
            guard model.takesStart else { return }
            dismiss()
            model.dictate(dictation)
        } label: {
            Label(MenuText.dictate, systemImage: "mic").frame(maxWidth: .infinity)
        }
        .disabled(!canDictate)
        // Nobody knows while the settings can't be read, and the notice says that.
        .help(!canDictate && Keychain.isAvailable ? MenuText.dictationOff : "")
        .accessibilityHint(!canDictate && Keychain.isAvailable ? MenuText.dictationOff : "")
    }
}

extension ScreenRecordingController {
    /// Not while the file is written.
    var isRecordingNow: Bool { isActive && machineState != .saving }
}

/// Open Kleoth, Settings…, Quit.
private struct MenuLastLine: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @Environment(\.openSettings) private var openSettings
    @State private var confirmQuit = false

    var body: some View {
        HStack(spacing: KleothMetrics.spacingM) {
            Button(WindowText.open) { MainWindow.shared.show(.meetings) }
            Spacer(minLength: 0)
            Button(MenuText.settings) {
                // An app without a Dock icon is not in front by itself.
                NSApplication.shared.activate(ignoringOtherApps: true)
                openSettings()
            }
            Spacer(minLength: 0)
            Button(MenuText.quit, action: quit)
        }
        .buttonStyle(.kleothRow)
        .confirmationDialog(quitDialogTitle, isPresented: $confirmQuit, titleVisibility: .visible) {
            Button("Quit Anyway", role: .destructive) { NSApplication.shared.terminate(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(quitDialogMessage)
        }
    }

    private func quit() {
        // Quitting kills any background transcription with it — warn
        // first so a freshly-stopped meeting isn't silently abandoned
        // (the audio stays on disk and resurfaces as "Not transcribed").
        // A meeting or a screen recording in flight is the same kind
        // of surprise: `applicationShouldTerminate` does stop and save
        // what was captured (screen recording §2.7; a meeting's lanes
        // and meta.json at once, the rest at the next launch —
        // unfinished-meetings design), but the user should choose
        // that, not discover it.
        if controller.isProcessing || controller.isRecording || screenRecording.isActive {
            confirmQuit = true
        } else {
            NSApplication.shared.terminate(nil)
        }
    }

    /// The quit guard covers three in-flight jobs. A capture leads (a screen
    /// recording first: it is the one the user is actively looking at), then
    /// a transcription.
    private var quitDialogTitle: String {
        if screenRecording.isActive { return "A screen recording is in progress." }
        if controller.isRecording { return "A meeting is being recorded." }
        if controller.isSavingMeeting { return "A meeting is being saved." }
        return "A meeting is still transcribing."
    }

    private var quitDialogMessage: String {
        var parts: [String] = []
        if screenRecording.isActive { parts.append("Quit saves what was recorded so far.") }
        if controller.isRecording {
            // `beginTerminationStop`: saved now, transcribed at the next launch
            // only with auto-transcribe on (`recoverUnfinishedMeetings`).
            parts.append(screenRecording.isActive
                ? "The meeting being recorded stops and is saved too."
                : "Quit stops the meeting and saves what was recorded so far.")
        }
        if controller.isSavingMeeting {
            // `beginTerminationStop` waits for a stop in flight within its budget;
            // what it doesn't finish, the next launch does.
            parts.append(controller.isRecording
                ? "A meeting stopped a moment ago is still being saved: Quit waits a few seconds for it."
                : "Quit waits a few seconds for it to be saved. Anything left is finished the next time Kleoth opens.")
        }
        if controller.isRecording || controller.isSavingMeeting {
            parts.append(controller.settings.autoTranscribe
                ? "It is transcribed the next time Kleoth opens."
                : "You can transcribe it later from the list.")
        }
        if controller.isProcessingBeyondSaving {
            parts.append(parts.isEmpty
                ? "Quitting stops the processing. The audio stays saved — you can transcribe it later from the list."
                : "A meeting is still transcribing, and quitting stops that — its audio stays saved.")
        }
        return parts.joined(separator: " ")
    }
}
