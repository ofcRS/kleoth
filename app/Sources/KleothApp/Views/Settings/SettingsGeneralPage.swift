import AppKit
import KeyboardShortcuts
import KleothCapture
import KleothCore
import SwiftUI

/// Settings → General: who you are and which microphone, where files go and
/// the recording shortcut, and the app itself.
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
        } header: {
            Text("You")
        }
        microphoneSection
        outputSection
        Section {
            // Check that never takes the recording shortcut's keys (and re-registers
            // this one if letting go of a shared key dropped it).
            KeyboardShortcuts.Recorder("Start / stop recording:", name: .toggleRecording) { _ in
                LiveCheckController.shared?.shortcutsChanged()
            }
        } header: {
            Text("Shortcuts")
        }
        updatesSection
        onboardingSection
    }

    /// The one microphone setting, honoured by meeting recordings, dictation
    /// and screen recordings (the pill's Microphone submenu writes the same
    /// value). A pick that is not connected stays selectable, says so, and
    /// falls back to the system input at capture time.
    private var microphoneSection: some View {
        Section {
            Picker("Microphone", selection: $inputDeviceId) {
                Text("Automatic").tag("")
                ForEach(inputDevices) { device in
                    Text(device.name).tag(device.id)
                }
                if !inputDeviceId.isEmpty, !inputDevices.contains(where: { $0.id == inputDeviceId }) {
                    Text("Not connected").tag(inputDeviceId)
                }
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
        } header: {
            Text("Microphone")
        } footer: {
            SettingsFooter(SettingsText.microphone)
        }
    }

    private var outputSection: some View {
        Section {
            LabeledContent("Folder") {
                HStack(spacing: KleothMetrics.spacingS) {
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                    Button("Change…", action: changeFolder)
                }
            }
        } header: {
            Text("Output")
        } footer: {
            if let tally {
                SettingsFooter(SettingsText.outputFolder, tally)
            } else {
                SettingsFooter(SettingsText.outputFolder)
            }
        }
    }

    /// The running version, Sparkle's daily check, and a check now. Inert in demo mode (no updater).
    private var updatesSection: some View {
        Section {
            LabeledContent("Version") {
                Text(updates.currentVersionLabel)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updates.automaticallyChecks },
                set: { updates.setAutomaticallyChecks($0) }
            ))
            .disabled(!updates.isEnabled)
            LabeledContent("Check now") {
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheckNow)
            }
        } header: {
            Text("Updates")
        } footer: {
            SettingsFooter(SettingsText.updates)
        }
    }

    /// Replays the first-run setup. Opening it does not reset any state.
    private var onboardingSection: some View {
        Section {
            Button("Show Welcome Window") {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "kleoth-onboarding")
            }
        } header: {
            Text("Onboarding")
        } footer: {
            SettingsFooter("Replay the first-run setup.")
        }
    }
}
