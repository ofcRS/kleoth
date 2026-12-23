import AppKit
import AVFoundation
import KleothCapture
import KleothCore
import SwiftUI

/// Settings → Permissions: what macOS lets Kleoth do. A row each, with its
/// state and the button that can change it.
struct SettingsPermissionsPage: View {
    var body: some View {
        Section {
            ForEach(Permission.allCases, id: \.self) { permission in
                SettingsPermissionRow(permission)
                    .id(SettingsAnchor.permission(permission))
            }
        } header: {
            SettingsSectionTitle("macOS permissions")
        }
    }
}

/// One permission: its line, whether macOS allows it, and the buttons that can
/// change that. Also on the page of what needs it, there with a `title` that
/// says what for and "How this works". macOS doesn't say whether call audio is
/// allowed, so that row says so and never "Allowed".
struct SettingsPermissionRow: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @EnvironmentObject private var after: AfterMeetingController
    private var permissions = PermissionReader()
    private let permission: Permission
    private let title: String
    private let help: SettingsHelpPopover?

    init(_ permission: Permission, title: String? = nil, help: SettingsHelpPopover? = nil) {
        self.permission = permission
        self.title = title ?? permission.title
        self.help = help
    }

    var body: some View {
        let state = permissions.state(permission)
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingS) {
                    switch state {
                    case .allowed: KleothStatusLabel("Allowed", systemImage: "checkmark.circle.fill", tone: .success)
                    case .notAsked, .refused: Text("Not allowed").foregroundStyle(.secondary)
                    case .unknown: EmptyView()    // its line says why
                    }
                    ForEach(permission.buttons(state), id: \.self) { button in
                        switch button {
                        case .allow:
                            Button("Allow…", action: allow)
                                .accessibilityLabel("Allow \(permission.title)")
                        case .openSystemSettings:
                            Button("Open System Settings") { NSWorkspace.shared.open(permission.systemSettings) }
                                .accessibilityLabel("Open System Settings for \(permission.title)")
                        }
                    }
                }
            } label: {
                SettingsRowLabel(title, line(state))
            }
            help
        }
        // Access can be given or taken back in System Settings while this
        // window is open, and macOS says nothing about it.
        .task { await permissions.poll(permission) }
    }

    private func line(_ state: Permission.State) -> String {
        switch permission {
        case .microphone: SettingsText.microphoneAccess
        case .callAudio: "\(SettingsText.callAudio)\n\(SettingsText.callAudioState)"
        case .accessibility:
            state == .allowed ? SettingsText.accessibility : "\(SettingsText.accessibility)\n\(SettingsText.shortcutSilent)"
        // A new grant counts only for the next launch.
        case .screenRecording: state == .allowed ? SettingsText.screenRecording : SettingsText.screenRecordingNotAllowed
        case .calendar: SettingsText.calendar(summaryAI: controller.aiInUse(.summary))
        case .reminders: SettingsText.remindersAccess
        }
    }

    /// Asks macOS. Never on a demo launch: that copy has no reasons to show,
    /// and macOS ends an app that asks without one.
    private func allow() {
        guard !DemoMode.isOn else { return }
        switch permission {
        case .microphone:
            Task {
                _ = await controller.requestMicrophoneAccess()
                permissions.refresh(.microphone)
            }
        case .callAudio:
            controller.primeSystemAudioPermission()
        case .accessibility:
            dictation.requestAccessibility()
        case .screenRecording:
            screenRecording.requestPermission()
        case .calendar:
            UserDefaults.standard.set(true, forKey: MenuView.calendarSuggestionKey)
            Task { await controller.requestCalendarAccess() }
        case .reminders:
            // Access only: the automation's switch stays as it is.
            Task {
                await after.requestRemindersAccess()
                permissions.refresh(.reminders)
            }
        }
    }
}

/// What macOS allows now, read without asking, for its rows and the Overview.
/// The controllers publish four of the states; the microphone's and Reminders'
/// are kept here, so a change shows too.
@MainActor
struct PermissionReader: DynamicProperty {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @EnvironmentObject private var after: AfterMeetingController
    @State private var microphone = RecordingController.microphoneStatus()
    @State private var reminders = ReminderStore.access

    var states: [Permission: Permission.State] {
        Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, state($0)) })
    }

    func state(_ permission: Permission) -> Permission.State {
        switch permission {
        case .microphone:
            switch microphone {
            case .authorized: .allowed
            case .notDetermined: .notAsked
            default: .refused
            }
        case .callAudio:
            .unknown
        // macOS doesn't tell a refusal from never asked.
        case .accessibility:
            dictation.isTrusted ? .allowed : .refused
        case .screenRecording:
            switch screenRecording.permissionState {
            case .granted: .allowed
            case .notDetermined: .notAsked
            case .deniedOrStale: .refused
            }
        case .calendar:
            controller.calendarAuthorized ? .allowed : controller.calendarAccessRefused ? .refused : .notAsked
        case .reminders:
            // A demo picture's is what `showInDemo` set.
            switch DemoMode.isOn ? after.remindersAccess : reminders {
            case .granted: .allowed
            case .notAsked: .notAsked
            case .refused: .refused
            }
        }
    }

    func refresh(_ permission: Permission) {
        switch permission {
        case .microphone:
            let now = RecordingController.microphoneStatus()
            if microphone != now { microphone = now }
        case .callAudio: break
        case .accessibility: dictation.refreshTrust()
        case .screenRecording: screenRecording.refreshPermission()
        case .calendar: controller.refreshCalendarStatus()
        case .reminders:
            let now = ReminderStore.access
            if reminders != now { reminders = now }
        }
    }

    /// Every second until the view goes.
    func poll(_ permissions: Permission...) async {
        while !Task.isCancelled {
            for permission in permissions { refresh(permission) }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
