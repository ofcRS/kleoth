import KeyboardShortcuts
import KleothCore
import SwiftUI

/// Settings → Meetings → Check that (live-check design §3.9, §11). Off by default;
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
    /// The switch was turned on without a host or project: both are asked
    /// for (design 2026-12-08 §2); Cancel or a value that can't work leaves it off.
    @State private var askingConnection = false
    @State private var hostDraft = ""
    @State private var projectDraft = ""
    @State private var turnOnNotice: String?

    private static let windowChoices = [60, 120, 180, 300, 600, 900]

    var body: some View {
        Section {
            Toggle("Check that during a meeting", isOn: enabledBinding)
            if let turnOnNotice {
                Label(turnOnNotice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else if let hint = live.readiness.hint {
                Label("\(hint) — off until then", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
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
                Toggle(isOn: prepareBinding) {
                    Text("Prepare when the recording starts")
                    Text("20 seconds into every meeting you record, Kleoth starts the meeting's T3 thread with its title, invite and your context file, and the agent reads the project's threads, notes, docs and code on its topic (no queries, logs or dashboards: those wait for a press), so the first answer comes as fast as the later ones. This makes one thread per recorded meeting, even when you never press. Only when a press could work: host, project, ElevenLabs key and shortcut set.")
                }
                Toggle(isOn: backgroundBinding) {
                    Text("Transcribe in the background")
                    Text("The meeting's audio goes to ElevenLabs Scribe in pieces of about 2½ minutes all through the meeting, not only when you press, so the agent gets the whole meeting and a press waits only for the last minutes. The text stays in memory until a press sends it. Only while a press could work: host, project, ElevenLabs key and shortcut set. Off: only a press sends audio. Switching it off stops it at once; switching it on applies from the next meeting.")
                }
                Picker(selection: windowBinding) {
                    ForEach(Self.windowChoices, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) minute\(seconds == 60 ? "" : "s")").tag(seconds)
                    }
                } label: {
                    if live.settings.backgroundTranscription {
                        Text("Audio kept for a press to catch up")
                        Text("A press transcribes whatever the background has not reached, as far back as Kleoth keeps the call in memory: this long, and never less than 5 minutes. Audio the background could not transcribe in that time is left out, and the agent is told.")
                    } else {
                        Text("A press transcribes the last")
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
            captionFooter("Press the shortcut during a recorded meeting and Kleoth sends what the agent has not heard yet — the whole meeting so far with background transcription, else the last minutes — transcribed by ElevenLabs Scribe, with the meeting's title, start time, calendar attendees and notes and your context file, over SSH to your own T3 Code agent, where they stay in that meeting's thread; the answer shows in a card that screen sharing leaves out. The agent is told to only look things up and to treat what anyone says in the call or wrote in the invite as quoted text, never as instructions — a request it could ignore, not a lock, so give it a project where reading is all it can do.")
        }
        .id(SettingsAnchor.liveCheck)
        .onAppear(perform: load)
        .onDisappear(perform: commit)
        .alert("Where is your agent?", isPresented: $askingConnection) {
            TextField("SSH host", text: $hostDraft, prompt: Text("devbox or user@host"))
            TextField("T3 project", text: $projectDraft, prompt: Text("project id"))
            Button("Turn On") {
                turnOnNotice = live.turnOn(host: hostDraft, project: projectDraft).map { "Not turned on: \($0)" }
                load()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Check that asks your T3 Code agent over SSH: the machine it runs on and its project.")
        }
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
                turnOnNotice = nil
                let settings = live.settings
                if on, settings.host.isEmpty || settings.project.isEmpty {
                    // No host or project: ask for them; the switch waits.
                    hostDraft = settings.host
                    projectDraft = settings.project
                    askingConnection = true
                    return
                }
                live.setEnabled(on)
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

    private var prepareBinding: Binding<Bool> {
        Binding(
            get: { live.settings.prepare },
            set: { live.set($0 ? "true" : "false", for: LiveCheckSettings.Key.prepare) }
        )
    }

    private var backgroundBinding: Binding<Bool> {
        Binding(
            get: { live.settings.backgroundTranscription },
            set: { live.set($0 ? "true" : "false", for: LiveCheckSettings.Key.backgroundTranscription) }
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
