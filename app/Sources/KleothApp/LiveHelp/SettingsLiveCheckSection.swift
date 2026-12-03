import KeyboardShortcuts
import KleothCore
import SwiftUI

/// Settings → Meetings → Check that (live-check design §3.9). Off by default;
/// the fields show once it is on. Text fields are drafts written on Return,
/// on Test and when the page goes away, so a half-typed host is never used.
struct SettingsLiveCheckSection: View {
    @EnvironmentObject private var live: LiveCheckController

    @State private var host = ""
    @State private var project = ""
    @State private var provider = ""
    @State private var model = ""
    @State private var sshOptions = ""
    @State private var contextFile = ""
    @State private var loaded = false

    private static let windowChoices = [60, 120, 180, 300, 600, 900]

    var body: some View {
        Section {
            Toggle("Check that during a meeting", isOn: enabledBinding)
            if live.settings.enabled {
                TextField("SSH host", text: $host, prompt: Text("devbox or user@host"))
                    .onSubmit(commit)
                TextField("T3 project", text: $project, prompt: Text("project id"))
                    .onSubmit(commit)
                TextField("T3 provider", text: $provider, prompt: Text("optional"))
                    .onSubmit(commit)
                TextField("T3 model", text: $model, prompt: Text("optional, with the provider"))
                    .onSubmit(commit)
                TextField("Extra ssh options", text: $sshOptions, prompt: Text("optional, e.g. -i ~/.ssh/id_ed25519"))
                    .onSubmit(commit)
                TextField("Context file", text: $contextFile, prompt: Text("optional Markdown file"))
                    .onSubmit(commit)
                Picker("Transcribe the last", selection: windowBinding) {
                    ForEach(Self.windowChoices, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) minute\(seconds == 60 ? "" : "s")").tag(seconds)
                    }
                }
                Picker("Keep an answer up", selection: cardBinding) {
                    ForEach(LiveCheckSettings.cardChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? "Until closed" : "\(seconds / 60) minute\(seconds == 60 ? "" : "s")").tag(seconds)
                    }
                }
                KeyboardShortcuts.Recorder("Shortcut:", name: .liveCheck) { _ in live.shortcutsChanged() }
                if live.shortcutCollides {
                    Label("This is also the shortcut that starts and stops recording. Pick another: Check that stays off until you do.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KleothPalette.failureTint)
                        .font(.callout)
                }
                LabeledContent {
                    Button(live.isTesting ? "Testing…" : "Test") {
                        commit()
                        live.test()
                    }
                    .disabled(live.isTesting)
                } label: {
                    testLabel
                }
            }
        } header: {
            Text("Check that")
        } footer: {
            captionFooter("Press the shortcut during a recorded meeting and Kleoth sends the call's last minutes (only what no earlier press sent) to ElevenLabs Scribe, then the transcript, the meeting's title, start time, calendar attendees and notes, and your context file over SSH to your own T3 Code agent, where they stay in that meeting's thread; the answer shows in a card that screen sharing leaves out. The agent is told to only look things up and to treat what anyone says in the call or wrote in the invite as quoted text, never as instructions — a request it could ignore, not a lock, so give it a project where reading is all it can do.")
        }
        .onAppear(perform: load)
        .onDisappear(perform: commit)
    }

    @ViewBuilder
    private var testLabel: some View {
        switch live.testResult {
        case .none:
            Text("Connection")
        case let .passed(message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(KleothPalette.successTint)
                .font(.callout)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(KleothPalette.failureTint)
                .font(.callout)
        }
    }

    // MARK: - Values

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { live.settings.enabled },
            set: { on in
                live.set(on ? "true" : "false", for: LiveCheckSettings.Key.enabled)
                if on { load() }
            }
        )
    }

    private var windowBinding: Binding<Int> {
        Binding(
            get: {
                let current = live.settings.windowSeconds
                return Self.windowChoices.contains(current) ? current : LiveCheckSettings.defaultWindowSeconds
            },
            set: { live.set(String($0), for: LiveCheckSettings.Key.windowSeconds) }
        )
    }

    private var cardBinding: Binding<Int> {
        Binding(
            get: { LiveCheckSettings.cardChoices.contains(live.settings.cardSeconds) ? live.settings.cardSeconds : 0 },
            set: { live.set(String($0), for: LiveCheckSettings.Key.cardSeconds) }
        )
    }

    private func load() {
        let settings = live.settings
        host = settings.host
        project = settings.project
        provider = settings.provider
        model = settings.model
        sshOptions = settings.sshOptions
        contextFile = settings.contextFile
        loaded = true
    }

    /// Writes the drafts that changed, then shows what is in effect: a
    /// cleared field falls back to `config.json`'s value when it has one
    /// (`LiveCheckSettings.overlaid`), and the field says so instead of
    /// staying empty.
    private func commit() {
        guard loaded else { return }
        let settings = live.settings
        let drafts: [(String, String, String)] = [
            (LiveCheckSettings.Key.host, host, settings.host),
            (LiveCheckSettings.Key.project, project, settings.project),
            (LiveCheckSettings.Key.provider, provider, settings.provider),
            (LiveCheckSettings.Key.model, model, settings.model),
            (LiveCheckSettings.Key.sshOptions, sshOptions, settings.sshOptions),
            (LiveCheckSettings.Key.contextFile, contextFile, settings.contextFile),
        ]
        var wrote = false
        for (key, draft, stored) in drafts {
            let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if value != stored {
                live.set(value, for: key)
                wrote = true
            }
        }
        if wrote { load() }
    }

    /// The standard quiet footer caption (the `SettingsMeetingDetectionSection` copy).
    private func captionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, KleothMetrics.spacingXS)
    }
}
