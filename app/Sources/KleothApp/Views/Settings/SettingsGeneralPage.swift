import AppKit
import KeyboardShortcuts
import KleothCapture
import KleothCore
import SwiftUI

/// Settings → General: your name and microphone, where files go and the
/// recording shortcut, and the app itself.
struct SettingsGeneralPage: View {
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var updates: UpdaterController
    @Environment(\.openWindow) private var openWindow

    @Binding private var userName: String
    /// A device UID; "" is Automatic.
    @Binding private var inputDeviceId: String
    @Binding private var inputDevices: [InputDevice]
    private let folder: String
    /// "12 meetings · 1.2 GB on disk"; nil until a size is known.
    private let tally: String?
    private let changeFolder: () -> Void
    private let save: SettingsSave

    init(
        userName: Binding<String>, inputDeviceId: Binding<String>, inputDevices: Binding<[InputDevice]>,
        folder: String, tally: String?, changeFolder: @escaping () -> Void, save: @escaping SettingsSave
    ) {
        _userName = userName
        _inputDeviceId = inputDeviceId
        _inputDevices = inputDevices
        self.folder = folder
        self.tally = tally
        self.changeFolder = changeFolder
        self.save = save
    }

    var body: some View {
        Section {
            SettingsField("Your name", line: SettingsText.userName, text: $userName, prompt: "You") { save(.userName) }
            microphone
        } header: {
            SettingsSectionTitle("You")
        }
        Section {
            folderRow
            // Check that never takes the recording shortcut's keys (and re-registers
            // this one if letting go of a shared key dropped it).
            KeyboardShortcuts.Recorder("Record a meeting", name: .toggleRecording) { _ in
                LiveCheckController.shared?.shortcutsChanged()
            }
        } header: {
            SettingsSectionTitle("Files and shortcuts")
        }
        Section {
            app
        } header: {
            SettingsSectionTitle("App")
        }
    }

    /// The one microphone setting, honoured by meeting recordings, dictation
    /// and screen recordings (the pill's Microphone submenu writes the same
    /// value). A pick that is not connected stays selectable, says so, and
    /// falls back to the system input at capture time.
    private var microphone: some View {
        Picker(selection: $inputDeviceId) {
            Text("Automatic").tag("")
            ForEach(inputDevices) { device in
                Text(device.name).tag(device.id)
            }
            if !inputDeviceId.isEmpty, !inputDevices.contains(where: { $0.id == inputDeviceId }) {
                Text("Not connected").tag(inputDeviceId)
            }
        } label: {
            SettingsRowLabel("Microphone", SettingsText.microphone)
        }
        .onChange(of: inputDeviceId) { _, newValue in
            let pick = newValue.isEmpty ? nil : newValue
            guard pick != dictation.inputDeviceId else { return }
            dictation.setInputDevice(pick)
        }
        // Devices come and go (a headset connecting) and CoreAudio posts
        // nothing SwiftUI can observe, so look gently while the page shows.
        .task {
            while !Task.isCancelled {
                let devices = InputDevices.list()
                if devices != inputDevices { inputDevices = devices }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var folderRow: some View {
        LabeledContent {
            Button("Change…", action: changeFolder)
                .accessibilityLabel("Change the folder")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Folder")
                Group {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                    Text([SettingsText.outputFolder, tally].compactMap { $0 }.joined(separator: " "))
                }
                .font(KleothFont.small)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// The running version, Sparkle's daily check, a check now, and the
    /// first-run setup again, which resets nothing. No updates in demo mode
    /// (no updater).
    @ViewBuilder
    private var app: some View {
        LabeledContent("Version") {
            Text(updates.currentVersionLabel)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        SettingsToggle("Check for updates every day", line: SettingsText.updates, isOn: Binding(
            get: { updates.automaticallyChecks },
            set: { updates.setAutomaticallyChecks($0) }
        ))
        .disabled(!updates.isEnabled)
        LabeledContent("Check now") {
            Button("Check for Updates…") { updates.checkForUpdates() }
                .disabled(!updates.canCheckNow)
        }
        LabeledContent("Welcome tour") {
            Button("Show") {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "kleoth-onboarding")
            }
            .accessibilityLabel("Show the welcome tour")
        }
    }
}
