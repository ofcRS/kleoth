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
        Section {
            SettingsCalendarRow()
        } header: {
            Text("Calendar")
        } footer: {
            SettingsFooter("A recording started during a calendar event — or from Up next in the menu — takes the event's title, and its meta.json keeps the event's people (names, e-mail addresses, replies), organizer, calendar and notes, on this Mac. Up next lists today's next calls. The calendar is read only on this Mac. Every summary request names the meeting and its people (the Participants line, as names); with personal context on, the event's notes and what Kleoth knows about those people go too. An event only on a calendar shared with you keeps its title, never its people or notes.")
        }
        SettingsLiveCheckSection()
        transcriptionSection
            .id(SettingsAnchor.transcription)
    }

    /// On-device transcription: the model's name, state and size with Download
    /// or Reveal, the language, and whether each recording is transcribed.
    private var transcriptionSection: some View {
        Section {
            HStack(spacing: KleothMetrics.spacingM) {
                Image(systemName: modelSymbol)
                    .font(.title3)
                    .foregroundStyle(modelTint)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Whisper Large v3 Turbo")
                        .font(.callout.weight(.medium))
                    Text(modelDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: KleothMetrics.spacingM)

                modelAction
            }
            .padding(.vertical, KleothMetrics.spacingXS)

            Picker(selection: $language) {
                ForEach(SettingsView.transcriptionLanguages, id: \.code) { language in
                    Text(language.label).tag(language.code)
                }
            } label: {
                // The grouped form shows the second line as the row's caption.
                Text("Language")
                Text(SettingsText.language)
            }
            // Each writes only a value the controller doesn't hold already:
            // the window's load sets the field too.
            .onChange(of: language) { _, newValue in
                guard RecordingController.normalizedTranscriptionLanguage(newValue)
                    != controller.settings.transcriptionLanguage else { return }
                controller.updateTranscriptionLanguage(newValue)
            }

            Toggle("Transcribe automatically after recording", isOn: $autoTranscribe)
                .onChange(of: autoTranscribe) { _, newValue in
                    guard newValue != controller.settings.autoTranscribe else { return }
                    controller.updateAutoTranscribe(newValue)
                }
        } header: {
            Text("On-device transcription")
        } footer: {
            SettingsFooter(SettingsText.onDeviceModel)
        }
    }

    // MARK: - The speech model

    private var modelSymbol: String {
        if model.progress != nil { return "arrow.down.circle" }
        return model.isDownloaded ? "checkmark.circle.fill" : "exclamationmark.circle"
    }

    private var modelTint: Color {
        if model.progress != nil { return .accentColor }
        return model.isDownloaded ? KleothPalette.successTint : KleothPalette.pendingTint
    }

    private var modelDetail: String {
        if let progress = model.progress { return "Downloading… \(Int(progress * 100))%" }
        if model.isDownloaded { return "Ready · \(Self.formatBytes(model.sizeBytes)) on disk" }
        return "Not downloaded — downloads automatically on first recording"
    }

    @ViewBuilder
    private var modelAction: some View {
        if let progress = model.progress {
            ProgressView(value: progress)
                .controlSize(.small)
                .frame(width: 84)
        } else if model.isDownloaded {
            Button("Reveal") { revealModel() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Show the downloaded model in Finder")
        } else {
            Button("Download") { Task { await controller.prewarmTranscriptionModel() } }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Download the on-device transcription model now")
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
