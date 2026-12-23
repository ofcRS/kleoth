import AppKit
import AVFoundation
import KleothCapture
import KleothCore
import SwiftUI

/// Settings → Permissions: what macOS lets Kleoth do. A row each, with its
/// state and the button that can change it. macOS doesn't say whether call
/// audio is allowed, so that row says so and never "Allowed".
///
/// The Accessibility and calendar rows other pages share (`SettingsPieces`)
/// are for a page about something else: here all six are built alike.
struct SettingsPermissionsPage: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @EnvironmentObject private var after: AfterMeetingController
    private var permissions = PermissionReader()

    var body: some View {
        Section {
            ForEach(Permission.allCases, id: \.self) { permission in
                row(permission, permissions.state(permission))
                    .id(SettingsAnchor.permission(permission))
            }
        } header: {
            // Access can be given or taken back in System Settings while this
            // window is open, and macOS says nothing about it.
            SettingsSectionTitle("macOS permissions")
                .task { await permissions.poll() }
        }
    }

    private func row(_ permission: Permission, _ state: Permission.State) -> some View {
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
                        Button("Allow…") { allow(permission) }
                            .accessibilityLabel("Allow \(permission.title)")
                    case .openSystemSettings:
                        Button("Open System Settings") { NSWorkspace.shared.open(permission.systemSettings) }
                            .accessibilityLabel("Open System Settings for \(permission.title)")
                    }
                }
            }
        } label: {
            SettingsRowLabel(permission.title, line(permission, state))
        }
    }

    private func line(_ permission: Permission, _ state: Permission.State) -> String {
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
    private func allow(_ permission: Permission) {
        guard !DemoMode.isOn else { return }
        switch permission {
        case .microphone:
            Task {
                _ = await controller.requestMicrophoneAccess()
                permissions.refresh()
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
                permissions.refresh()
            }
        }
    }
}

/// What macOS allows now, read without asking, for this page and the Overview.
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

    func refresh() {
        controller.refreshCalendarStatus()
        dictation.refreshTrust()
        screenRecording.refreshPermission()
        if microphone != RecordingController.microphoneStatus() { microphone = RecordingController.microphoneStatus() }
        if reminders != ReminderStore.access { reminders = ReminderStore.access }
    }

    /// Every second until the page goes.
    func poll() async {
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
