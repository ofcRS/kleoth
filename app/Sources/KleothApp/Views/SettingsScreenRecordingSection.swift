import SwiftUI
import AppKit
import KleothCapture
import KleothCore

/// Settings → Permissions → Screen Recording: the TCC state.
///
/// Screen recording has no preference of its own: every knob it could have
/// (frame rate, bit rate) is derived (`CaptureGeometry`) or chosen per
/// recording at the picker.
///
/// Reaches the controller through `@EnvironmentObject` only — never
/// `ScreenRecordingController.shared`. Reading a `@Published` through a plain
/// static does not subscribe the view, so the polled permission state would
/// never refresh on screen.
struct SettingsScreenRecordingSection: View {
    @EnvironmentObject private var screenRecording: ScreenRecordingController

    var body: some View {
        Section {
            permissionRow
                // Screen Recording TCC can be granted (or revoked) in System
                // Settings while this window is open and macOS posts no
                // notification for it, so poll gently — the same idiom as the
                // dictation section's Accessibility row. It rides on the
                // always-present permission row rather than the Section itself
                // (a `Form` should see an unmodified `Section`), and `.task`
                // cancels the loop when the row goes away.
                //
                // Note the honest caveat this polling exposes: a *fresh* grant
                // does not flip this row green, because
                // `CGPreflightScreenCaptureAccess()` answers for the process as
                // it was launched. It flips after the relaunch — which is
                // exactly what the not-granted copy tells the user to do.
                .task {
                    while !Task.isCancelled {
                        screenRecording.refreshPermission()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
        } header: {
            Text("Screen Recording")
        } footer: {
            captionFooter(SettingsText.screenRecording)
        }
    }

    // MARK: - Permission

    /// The outer `VStack` is deliberately unconditional: the granted and
    /// not-granted bodies swap inside it, so the view identity — and with it
    /// the 1 Hz `.task` above — survives the flip.
    private var permissionRow: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            if screenRecording.permissionState == .granted {
                KleothStatusLabel("Screen Recording access granted", systemImage: "checkmark.circle.fill", tone: .success)
                    .font(.callout)
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: KleothMetrics.spacingS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Recording access")
                            .font(.callout)
                        Text(SettingsText.screenRecordingNotAllowed)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button("Open System Settings") { openScreenRecordingSettings() }
                }
            }
        }
    }

    private func openScreenRecordingSettings() {
        guard let url = URL(string: ScreenRecordingPermission.settingsURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Section helpers

    /// The standard quiet footer caption used under each Settings section.
    private func captionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, KleothMetrics.spacingXS)
    }
}
