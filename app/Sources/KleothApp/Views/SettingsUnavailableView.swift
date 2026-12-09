import SwiftUI
import KleothCore

/// What the Settings window shows until the settings item is read
/// (`SettingsAccess`): while macOS's "allow access" prompt is up, and after
/// it was denied or could not be shown. No form: its fields would hold
/// defaults that look like the user's settings, and nothing typed there
/// could be saved (design `docs/plans/2026-12-09-settings-unavailable.md`).
struct SettingsUnavailableView: View {
    @ObservedObject var access: SettingsAccess

    var body: some View {
        VStack(spacing: KleothMetrics.spacingL) {
            Spacer(minLength: 0)
            switch access.availability {
            case .loading:
                ProgressView()
                    .controlSize(.regular)
                Text("Loading settings…")
                    .font(.title3.weight(.semibold))
                Text("If macOS asks whether Kleoth may use its saved settings, click Always Allow.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            case .unavailable(let status):
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundStyle(KleothPalette.pendingTint)
                    .accessibilityHidden(true)
                Text("Kleoth can't read its settings")
                    .font(.title3.weight(.semibold))
                Text("Your settings and API keys are kept in the Keychain. \(SettingsKeychainStatus.describe(status)) Click Allow Access, then choose Always Allow when macOS asks.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Allow Access…") { access.retry() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(access.isReading)
                Text("Nothing is changed until Kleoth can read them. Meetings can still be recorded; dictation, automatic transcription and the other automatic features wait.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .available:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 440)
        .padding(KleothMetrics.spacingXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The popover's line while the settings can't be read: the same state and
/// the same button as Settings, one card. Not shown while the first read is
/// merely in flight (macOS's own prompt is what the user sees then).
struct SettingsUnavailableNotice: View {
    @ObservedObject var access: SettingsAccess

    var body: some View {
        if case .unavailable(let status) = access.availability {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                Label("Kleoth can't read its settings", systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(KleothPalette.pendingTint)
                Text("\(SettingsKeychainStatus.describe(status)) Until you allow access, nothing is saved and automatic features wait.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer(minLength: 0)
                    Button("Allow Access…") { access.retry() }
                        .disabled(access.isReading)
                        .help("Show macOS's prompt again; choose Always Allow")
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .kleothCard(padding: KleothMetrics.spacingM)
        }
    }
}
