import KleothCore
import SwiftUI

/// Settings → Permissions: what macOS lets Kleoth do.
struct SettingsPermissionsPage: View {
    var body: some View {
        Section {
            SettingsAccessibilityRow()
        } header: {
            Text("Accessibility")
        }
        .id(SettingsAnchor.permission(.accessibility))
        SettingsScreenRecordingSection()
            .id(SettingsAnchor.permission(.screenRecording))
        Section {
            SettingsCalendarRow()
        } header: {
            Text("Calendar")
        }
        .id(SettingsAnchor.permission(.calendar))
    }
}
