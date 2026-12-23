import SwiftUI
import KleothCore
import KleothPillUI

/// Settings → Meetings → Starting a meeting: call detection (meetings-in-the-pill
/// design §3.2.7), off by default, and the calendar that names meetings. Under
/// the switch the reason the watcher can't start, when the controller reports
/// one, then one row per "Never for …" answer with Remove.
///
/// Reads `MeetingDetectionController` through `@EnvironmentObject` (injected
/// into the Settings scene only), so every change — a "Never for …" clicked on
/// the pill while this window is open — shows at once.
struct SettingsMeetingDetectionSection: View {
    @EnvironmentObject private var detection: MeetingDetectionController
    @EnvironmentObject private var controller: RecordingController

    var body: some View {
        Section {
            SettingsToggle(
                "Offer to record calls", line: SettingsText.offerCalls, isOn: enabledBinding,
                help: SettingsHelpPopover(about: "Offer to record calls", text: SettingsHelp.calls))

            // Only while something wants the watcher (this toggle, or a
            // meeting recording) and Core Audio refused it; cleared otherwise.
            if let reason = detection.unavailableReason {
                Text(reason)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
            }

            ForEach(neverRows) { row in
                LabeledContent {
                    Button("Remove") { detection.unignore(key: row.key) }
                        .accessibilityLabel("Remove: \(row.label)")
                } label: {
                    SettingsRowLabel(row.label, row.note)
                }
            }

            calendarRow
        } header: {
            SettingsSectionTitle("Starting a meeting")
        }
    }

    // MARK: - Calendar

    private var calendarRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent {
                SettingsCalendarAccess()
            } label: {
                SettingsRowLabel(
                    "Name meetings from your calendar", SettingsText.calendar(summaryAI: controller.aiInUse(.summary)))
            }
            SettingsHelpPopover(about: "Name meetings from your calendar", text: SettingsHelp.calendar)
        }
    }

    // MARK: - Toggle

    /// Straight through to the controller, which persists it and starts or
    /// stops the watcher (pre-flight M-11: no local mirror to keep in sync).
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { detection.isEnabled },
            set: { detection.setEnabled($0) }
        )
    }

    // MARK: - Never list

    private struct NeverRow: Identifiable {
        let key: String
        /// The pill button's own words: "Never for Zoom", "Never for calls in
        /// Chrome", "Never for Chrome".
        let label: String
        /// What stays offered, for a `browser:` entry only.
        let note: String?
        var id: String { key }
    }

    /// The ignored sources, worded exactly as the pill's button was
    /// (`MeetingPillAction.neverOffer(...).title`), so "calls in Chrome" and
    /// plain "Chrome" — two entries with the same stored name — stay apart.
    /// A `browser:` entry silences only mic use where no call was seen, so it
    /// says what is still offered (the pill button's tooltip, §3.2.4).
    private var neverRows: [NeverRow] {
        detection.ignored.map { key, storedName in
            let trimmed = storedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? key : trimmed
            return NeverRow(
                key: key,
                label: MeetingPillAction.neverOffer(key: key, name: name).title,
                note: key.hasPrefix("browser:") ? "Google Meet and other calls in \(name) are still offered" : nil
            )
        }
        .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}

/// Calendar access in its three states (personal-context design §1): given,
/// never asked (Enable: the one request, as the popover's suggestion and
/// onboarding make it), or refused (only System Settings can change it then).
struct SettingsCalendarAccess: View {
    @EnvironmentObject private var controller: RecordingController

    var body: some View {
        Group {
            if controller.calendarAuthorized {
                KleothStatusLabel("Allowed", systemImage: "checkmark.circle.fill", tone: .success)
                    .labelStyle(.titleAndIcon)
            } else if controller.calendarAccessRefused {
                HStack(spacing: KleothMetrics.spacingS) {
                    Text("Not allowed")
                        .foregroundStyle(.secondary)
                    Button("Open System Settings") { NSWorkspace.shared.open(Permission.calendar.systemSettings) }
                }
            } else {
                Button("Enable") {
                    UserDefaults.standard.set(true, forKey: MenuView.calendarSuggestionKey)
                    Task { await controller.requestCalendarAccess() }
                }
                .accessibilityLabel("Enable: Name meetings from your calendar")
                .disabled(DemoMode.isOn)
            }
        }
        .onAppear { controller.refreshCalendarStatus() }
    }
}
