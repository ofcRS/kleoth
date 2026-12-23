import KleothCapture
import KleothCore
import SwiftUI

/// Settings → Overview (design 2026-12-08 §6): what Kleoth will do, one
/// plain line per feature — Ready, Off, or what it needs — and one button to
/// the exact control. The words come from `SetupOverview` (KleothCore).
struct SettingsOverviewSection: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var after: AfterMeetingController
    @EnvironmentObject private var live: LiveCheckController
    @ObservedObject private var apps = AIAppsController.shared
    @State private var modelDownloaded = false

    var body: some View {
        let rows = SetupOverview.rows(facts)
        ForEach(SetupOverview.Group.allCases, id: \.self) { group in
            Section {
                ForEach(rows.filter { $0.group == group }) { row in
                    line(row)
                }
            } header: {
                Text(group.rawValue)
            }
        }
        .onAppear {
            modelDownloaded = LocalTranscriber.cachedModelInfo().downloaded
            apps.refresh()
        }
    }

    private var facts: SetupOverview.Facts {
        let summaries: Result<String, ProviderError>? = controller.providerStatus.map { status in
            status.summary.map(\.provider.displayName)
        }
        return SetupOverview.Facts(
            onDeviceModelDownloaded: modelDownloaded,
            autoTranscribe: controller.settings.autoTranscribe,
            hasElevenLabsKey: controller.hasElevenLabsKey,
            summaries: summaries,
            afterMeeting: after.setup,
            liveCheck: live.readiness,
            connectedApps: apps.connectedApps)
    }

    private func line(_ row: SetupOverview.Row) -> some View {
        LabeledContent {
            HStack(spacing: KleothMetrics.spacingS) {
                status(row)
                Button(row.state == .ready ? "Open" : "Set Up") { go(row.target) }
                    .controlSize(.small)
            }
        } label: {
            Text(row.title)
            Text(row.description)
        }
    }

    @ViewBuilder
    private func status(_ row: SetupOverview.Row) -> some View {
        switch row.state {
        case .ready?:
            Label(row.detail.map { "Ready · \($0)" } ?? "Ready", systemImage: "checkmark.circle.fill")
                .foregroundStyle(KleothPalette.successTint)
        case .off?:
            Text(row.detail.map { "Off · \($0)" } ?? "Off")
                .foregroundStyle(.secondary)
        case .needs(let what)?:
            Label(what, systemImage: "circle.dashed")
                .foregroundStyle(KleothPalette.pendingTint)
        case nil:
            Text(row.detail ?? "Looking…")
                .foregroundStyle(.secondary)
        }
    }

    private func go(_ target: SetupOverview.Target) {
        let routing = SettingsRouting.shared
        switch target {
        case .transcription: routing.go(to: .meetings, anchor: SettingsAnchor.transcription)
        case .cloudTranscription: routing.go(to: .accounts, anchor: SettingsAnchor.elevenLabs)
        case .summaries: routing.go(to: .accounts, anchor: SettingsAnchor.summaries)
        case .afterMeeting(let action): routing.go(to: .afterMeeting, anchor: SettingsAnchor.afterMeeting(action))
        case .liveCheck: routing.go(to: .meetings, anchor: SettingsAnchor.liveCheck)
        case .aiApps: routing.go(to: .aiApps, anchor: SettingsAnchor.aiApps)
        }
    }
}
