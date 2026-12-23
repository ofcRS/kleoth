import KleothCapture
import KleothCore
import SwiftUI

/// Settings → Overview: what happens after each meeting, what the user can
/// start and what macOS allows, a row each with its state and one button to
/// the exact control. The rows and their words come from `SettingsOverview`
/// (KleothCore).
struct SettingsOverviewSection: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var after: AfterMeetingController
    @EnvironmentObject private var live: LiveCheckController
    @ObservedObject private var apps = AIAppsController.shared
    private var permissions = PermissionReader()
    @State private var modelDownloaded = false
    /// The last `AppConfig.coverStatus()`; empty until the first one lands.
    @State private var coverEngines: [CoverEngine: ProviderAvailability] = [:]

    var body: some View {
        let rows = SettingsOverview.rows(facts)
        Section {
            ForEach(rows.filter { $0.group == .afterMeeting }) { line($0) }
        } header: {
            // What the facts are read from hangs on this one title: on the
            // sections it would run once for each.
            SettingsSectionTitle(SettingsOverview.Group.afterMeeting.rawValue)
                .onAppear {
                    readModel()
                    apps.refresh()
                }
                .onChange(of: controller.modelDownloadProgress) { _, progress in
                    if progress == nil { readModel() }
                }
                .task { await permissions.poll(.microphone, .accessibility, .screenRecording, .calendar, .reminders) }
                // Cheap: the shared detector caches for 10 min.
                .task {
                    while !Task.isCancelled {
                        let engines = await AppConfig.coverStatus()
                        guard !Task.isCancelled else { return }
                        if engines != coverEngines { coverEngines = engines }
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
        }
        ForEach([SettingsOverview.Group.onRequest, .macOS], id: \.self) { group in
            Section {
                ForEach(rows.filter { $0.group == group }) { line($0) }
            } header: {
                SettingsSectionTitle(group.rawValue)
            }
        }
    }

    private func readModel() { modelDownloaded = LocalTranscriber.cachedModelInfo().downloaded }

    private var facts: SettingsOverview.Facts {
        let covers = controller.settings.coverSettings
        return SettingsOverview.Facts(
            modelDownloaded: modelDownloaded,
            autoTranscribe: controller.settings.autoTranscribe,
            hasElevenLabsKey: controller.hasElevenLabsKey,
            summaries: controller.providerStatus.map { $0.summary.map(\.provider) },
            coverEngine: covers.engine,
            coverEngines: coverEngines,
            coversAutomatic: covers.automatic,
            afterMeeting: after.setup,
            dictation: DictationSetup.readiness(
                isOn: dictation.isEnabled, hasKey: controller.hasElevenLabsKey, isTrusted: dictation.isTrusted),
            dictationAI: controller.aiInUse(.dictation),
            localServer: controller.settings.providerSettings.localServerURL,
            liveCheck: live.readiness,
            hasContextFile: !live.settings.contextFile.isEmpty,
            connectedApps: apps.connectedApps,
            permissions: permissions.states)
    }

    private func line(_ row: SettingsOverview.Row) -> some View {
        // Several permissions in one row: their names, then what they share.
        let isList = row.group == .macOS && row.anchor == nil
        return LabeledContent {
            HStack(spacing: KleothMetrics.spacingS) {
                if isList {
                    if row.state == .ready {
                        KleothStatusLabel(row.title, systemImage: "checkmark.circle.fill", tone: .success)
                    } else {
                        Text(row.title).foregroundStyle(.secondary)
                    }
                } else {
                    status(row)
                }
                Button(needsSetup(row) ? "Set Up" : "Open") { SettingsRouting.shared.go(to: row.page, anchor: row.anchor) }
                    .accessibilityLabel("\(needsSetup(row) ? "Set Up" : "Open"): \(row.title)")
            }
        } label: {
            SettingsRowLabel(isList ? row.line ?? row.title : row.title, isList ? nil : row.line)
        }
    }

    /// Off or lacking something; not while that is still looked up.
    private func needsSetup(_ row: SettingsOverview.Row) -> Bool { row.state.map { !$0.isReady } ?? false }

    @ViewBuilder
    private func status(_ row: SettingsOverview.Row) -> some View {
        switch row.state {
        case .ready?:
            KleothStatusLabel(row.detail.map { "Ready · \($0)" } ?? "Ready", systemImage: "checkmark.circle.fill", tone: .success)
        case .off?:
            Text(row.detail.map { "Off · \($0)" } ?? "Off")
                .foregroundStyle(.secondary)
        case .needs(let what)?:
            KleothStatusLabel(what, systemImage: "circle.dashed", tone: .pending)
        case nil:
            Text(row.detail ?? "Looking…")
                .foregroundStyle(.secondary)
        }
    }
}
