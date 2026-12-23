import AppKit
import KleothCapture
import KleothCore
import SwiftUI

/// Settings → Meetings: what happens before, during and after a recording.
struct SettingsMeetingsPage: View {
    @EnvironmentObject private var controller: RecordingController

    /// A Whisper language code, or "auto".
    @Binding private var language: String
    @Binding private var autoTranscribe: Bool
    private let model: SpeechModelStatus

    init(language: Binding<String>, autoTranscribe: Binding<Bool>, model: SpeechModelStatus) {
        _language = language
        _autoTranscribe = autoTranscribe
        self.model = model
    }

    var body: some View {
        SettingsMeetingDetectionSection()
        SettingsLiveCheckSection()
        afterSection
            .id(SettingsAnchor.transcription)
    }

    /// Whether each recording is transcribed, in which language, and the
    /// model that does it.
    private var afterSection: some View {
        Section {
            SettingsToggle(
                "Transcribe every meeting",
                line: SettingsText.transcribeEveryMeeting(
                    summaryAI: controller.aiInUse(.summary), localServer: controller.settings.providerSettings.localServerURL),
                isOn: $autoTranscribe)
                // Each writes only a value the controller doesn't hold already:
                // the window's load sets the field too.
                .onChange(of: autoTranscribe) { _, newValue in
                    guard newValue != controller.settings.autoTranscribe else { return }
                    controller.updateAutoTranscribe(newValue)
                }

            Picker(selection: $language) {
                ForEach(SettingsView.transcriptionLanguages, id: \.code) { language in
                    Text(language.label).tag(language.code)
                }
            } label: {
                SettingsRowLabel("Language spoken", SettingsText.language)
            }
            .onChange(of: language) { _, newValue in
                guard RecordingController.normalizedTranscriptionLanguage(newValue)
                    != controller.settings.transcriptionLanguage else { return }
                controller.updateTranscriptionLanguage(newValue)
            }

            LabeledContent {
                modelAction
            } label: {
                SettingsRowLabel("Speech model on this Mac", modelLine)
            }
        } header: {
            SettingsSectionTitle("After you stop")
        }
    }

    // MARK: - The speech model

    /// Its name, and whether it is here.
    private var modelLine: String {
        let name = "Whisper Large v3 Turbo"
        if let progress = model.progress { return "\(name). Downloading… \(Int(progress * 100))%" }
        guard model.isDownloaded else { return "\(name)\n\(SettingsText.modelNotDownloaded)" }
        return "\(name). Ready, \(Self.formatBytes(model.sizeBytes)) on disk."
    }

    @ViewBuilder
    private var modelAction: some View {
        if let progress = model.progress {
            ProgressView(value: progress)
                .controlSize(.small)
                .frame(width: 84)
        } else if model.isDownloaded {
            Button("Show in Finder") { revealModel() }
        } else {
            Button("Download") { Task { await controller.prewarmTranscriptionModel() } }
                .help(SettingsText.onDeviceModel)
        }
    }

    private func revealModel() {
        if let (folder, _) = LocalTranscriber.cachedModel(variant: LocalTranscriber.defaultModel) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    /// "626 MB"
    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
