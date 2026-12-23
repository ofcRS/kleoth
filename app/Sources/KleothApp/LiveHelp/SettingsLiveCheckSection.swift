import KeyboardShortcuts
import KleothCore
import SwiftUI

/// Settings → Meetings → During a meeting: Check that (live-check design §3.9,
/// §11). Off by default; its rows show once it is on, and the agent's
/// connection is edited in a sheet (`AgentSheet`).
struct SettingsLiveCheckSection: View {
    @EnvironmentObject private var live: LiveCheckController

    var body: some View {
        Section {
            SettingsToggle(
                "Check that",
                line: SettingsText.checkThat(
                    on: live.settings.enabled, background: live.settings.backgroundTranscription, contextFile: hasContextFile),
                isOn: enabledBinding,
                help: SettingsHelpPopover(about: "Check that", text: SettingsHelp.checkThat))
            if let hint = live.readiness.hint {
                SettingsHint(hint, button: lacksOnlyTheKey ? ("Add Key…", {
                    SettingsRouting.shared.go(to: .aiAndKeys, anchor: .keys)
                }) : nil)
            }
            if live.settings.enabled {
                KeyboardShortcuts.Recorder("Shortcut", name: .liveCheck) { _ in live.shortcutsChanged() }
                if live.shortcutCollides {
                    KleothStatusLabel(SettingsText.shortcutTaken, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                        .font(KleothFont.small)
                }
                SettingsToggle(
                    "Read up when the meeting starts", line: SettingsText.prepareAtStart(contextFile: hasContextFile),
                    isOn: binding(\.prepare, LiveCheckSettings.Key.prepare))
                SettingsToggle(
                    "Transcribe during the call", line: SettingsText.backgroundTranscription,
                    isOn: binding(\.backgroundTranscription, LiveCheckSettings.Key.backgroundTranscription))
                agentRow
            }
        } header: {
            SettingsSectionTitle("During a meeting")
        }
        .id(SettingsAnchor.liveCheck)
    }

    // MARK: - The agent

    private var agentRow: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingS) {
                    Button(live.isTesting ? "Testing…" : "Test") { live.test() }
                        .disabled(live.isTesting)
                        .accessibilityLabel(live.isTesting ? "Testing the agent" : "Test the agent")
                    Button("Edit…") { SettingsRouting.shared.open(AgentSheet(.checkThat, turningOn: false)) }
                        .accessibilityLabel("Edit the agent")
                }
            } label: {
                SettingsRowLabel("Agent", agentLine)
            }
            testResult
        }
    }

    /// "devbox, project 0f3c1a52-inv…"; before either is set, what they are.
    private var agentLine: String {
        let project = live.settings.project
        let parts = [live.settings.host, project.isEmpty ? "" : "project \(project.prefix(12))\(project.count > 12 ? "…" : "")"]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? SettingsText.agentMachine : parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var testResult: some View {
        switch live.testResult {
        case .none:
            EmptyView()
        case let .passed(message):
            KleothStatusLabel(message, systemImage: "checkmark.circle.fill", tone: .success)
                .font(KleothFont.small)
        case let .failed(message):
            KleothStatusLabel(message, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                .font(KleothFont.small)
        }
    }

    // MARK: - Values

    private var hasContextFile: Bool { !live.settings.contextFile.isEmpty }

    /// On, and a key is all it still needs: that is on another page.
    private var lacksOnlyTheKey: Bool {
        !live.readiness.isReady && live.settings.readiness(hasScribeKey: true).isReady
    }

    /// Reads the stored value: without a host or project the switch opens the
    /// agent's sheet, whose Turn On turns it on (design 2026-12-08 §2); Cancel
    /// leaves it off.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { live.settings.enabled },
            set: { on in
                guard !on || !(live.settings.host.isEmpty || live.settings.project.isEmpty) else {
                    return SettingsRouting.shared.open(AgentSheet(.checkThat, turningOn: true))
                }
                live.setEnabled(on)
            }
        )
    }

    private func binding(_ value: KeyPath<LiveCheckSettings, Bool>, _ key: String) -> Binding<Bool> {
        Binding(
            get: { live.settings[keyPath: value] },
            set: { live.set($0 ? "true" : "false", for: key) }
        )
    }
}
