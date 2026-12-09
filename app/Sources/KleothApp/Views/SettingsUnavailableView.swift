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
                if SettingsKeychainStatus.canAskAgain(status) {
                    Text("Your settings and API keys are kept in the Keychain. \(SettingsKeychainStatus.describe(status)) Click Allow Access, then choose Always Allow when macOS asks.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Access…") { access.retry() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(access.isReading)
                } else {
                    Text(SettingsUnavailableText.undecodable)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                if SettingsKeychainStatus.canAskAgain(status) {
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
                } else {
                    Text(SettingsUnavailableText.undecodable)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .kleothCard(padding: KleothMetrics.spacingM)
        }
    }
}

/// The words for an item Kleoth can read but not decode (`errSecDecode`):
/// reading again changes nothing, so there is no Allow Access, and Kleoth
/// never writes over it.
enum SettingsUnavailableText {
    static let undecodable = "The Keychain item Kleoth keeps them in (\"dev.kleoth\", account \"settings\") holds something Kleoth can't decode, so Kleoth leaves it as it is and saves nothing. To start over with default settings, delete that item in Keychain Access, then quit and open Kleoth again."
}

/// A meeting recorded while the settings could not be read, in a folder that
/// is not the user's meetings folder, that Kleoth could not move there (a
/// folder of that name already there, another disk). It stays where it is;
/// this card says where, until it is moved or dismissed.
struct MeetingLeftOutsideNotice: View {
    let meeting: RecordingController.MeetingLeftOutside
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            Label("A meeting is outside your meetings folder", systemImage: "folder.badge.questionmark")
                .font(.callout.weight(.medium))
                .foregroundStyle(KleothPalette.pendingTint)
            Text("\(meeting.name) was recorded while Kleoth couldn't read its settings, into \((meeting.path as NSString).deletingLastPathComponent). \(meeting.reason)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer(minLength: 0)
                Button("Dismiss", action: dismiss)
                    .help("Kleoth stops reminding you; the folder stays where it is")
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: meeting.path, isDirectory: true)])
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kleothCard(padding: KleothMetrics.spacingM)
    }
}
