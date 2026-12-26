import SwiftUI
import KleothCore

/// What the Settings window shows until the settings item is read
/// (`SettingsAccess`): while macOS's "allow access" prompt is up, and after
/// it was denied or could not be shown. No form: its fields would hold
/// defaults that look like the user's settings, and nothing typed there
/// could be saved (design `docs/plans/2026-12-09-settings-unavailable.md`).
struct SettingsUnavailableView: View {
    @ObservedObject var access: SettingsAccess
    @EnvironmentObject private var updates: UpdaterController

    var body: some View {
        SettingsUnavailableContent(availability: access.availability, isReading: access.isReading, retry: access.retry)
            // An update may be the way out.
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: KleothMetrics.spacingM) {
                    Text("Kleoth \(updates.currentVersionLabel)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .disabled(!updates.canCheckNow)
                }
                .padding(KleothMetrics.spacingL)
            }
    }
}

/// `SettingsUnavailableView` from plain values.
struct SettingsUnavailableContent: View {
    let availability: SettingsAvailability
    let isReading: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: KleothMetrics.spacingL) {
            Spacer(minLength: 0)
            switch availability {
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
                    Text(SettingsText.settingsUnreadable(reason: SettingsKeychainStatus.describe(status)))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Access…", action: retry)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isReading)
                } else {
                    // Read but not decoded: reading again changes nothing.
                    Text(SettingsText.settingsBroken)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(SettingsText.settingsUnreadableNow)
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
        SettingsUnavailableCard(availability: access.availability, isReading: access.isReading, retry: access.retry)
    }
}

/// `SettingsUnavailableNotice` from plain values.
struct SettingsUnavailableCard: View {
    let availability: SettingsAvailability
    let isReading: Bool
    let retry: () -> Void

    var body: some View {
        if case .unavailable(let status) = availability {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                KleothStatusLabel("Kleoth can't read its settings", systemImage: "lock.trianglebadge.exclamationmark", tone: .pending)
                    .font(.callout.weight(.medium))
                if SettingsKeychainStatus.canAskAgain(status) {
                    Text(SettingsText.settingsUnreadable(reason: SettingsKeychainStatus.describe(status)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer(minLength: 0)
                        Button("Allow Access…", action: retry)
                            .disabled(isReading)
                            .help("Show macOS's prompt again; choose Always Allow")
                    }
                    .controlSize(.small)
                } else {
                    Text(SettingsText.settingsBroken)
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

/// A meeting recorded while the settings could not be read, in a folder that
/// is not the user's meetings folder, that Kleoth could not move there (a
/// folder of that name already there, another disk). It stays where it is;
/// this card says where, until it is moved or dismissed.
struct MeetingLeftOutsideNotice: View {
    let meeting: RecordingController.MeetingLeftOutside
    let dismiss: () -> Void

    private var folder: String {
        ((meeting.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            KleothStatusLabel("A meeting is outside your meetings folder", systemImage: "folder.badge.questionmark", tone: .pending)
                .font(.callout.weight(.medium))
            Text(SettingsText.meetingElsewhere(name: meeting.name, folder: folder, reason: meeting.reason))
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

/// A settings write the Keychain refused (locked, a cancelled prompt, a disk
/// error): the change is in memory but not stored, and would be gone after a
/// relaunch. Shown in Settings and the popover until a write gets through;
/// Try Again writes once more. Nothing while every change is stored.
struct SettingsWriteFailureNotice: View {
    @ObservedObject var access: SettingsAccess

    var body: some View {
        if let status = access.writeFailure { SettingsWriteFailureCard(status: status) { access.retryWrite() } }
    }
}

/// `SettingsWriteFailureNotice` from plain values.
struct SettingsWriteFailureCard: View {
    let status: Int32
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            KleothStatusLabel(SettingsKeychainStatus.writeFailureMessage(status), systemImage: "exclamationmark.triangle", tone: .pending)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(SettingsText.changeNotSaved)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer(minLength: 0)
                Button("Try Again", action: retry)
                    .help("Save your settings to the Keychain again")
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kleothCard(padding: KleothMetrics.spacingM)
    }
}
