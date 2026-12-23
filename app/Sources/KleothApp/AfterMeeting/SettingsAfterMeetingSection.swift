import AppKit
import KleothCore
import SwiftUI

/// Settings → After a Meeting (design 2026-12-06 §9): one section per action,
/// each its own switch, off by default. Text fields are drafts written on
/// Return and when the page goes away. Each caption says what leaves the Mac;
/// each section ends with the action's last result across all meetings.
struct SettingsAfterMeetingSection: View {
    @EnvironmentObject private var after: AfterMeetingController

    @State private var fileName = ""
    @State private var webhookURL = ""
    @State private var webhookSecret = ""
    @State private var commandPath = ""
    @State private var loaded = false
    /// The webhook switch was turned on without a URL: the URL is asked for
    /// (design 2026-12-08 §2); Cancel or a URL that can't work leaves it off.
    @State private var askingWebhookURL = false
    @State private var webhookDraft = ""
    /// Why the last turn-on was refused, by action, under its switch.
    @State private var turnOnNotice: [AfterMeetingAction: String] = [:]
    /// Your prompt's drafts, and the sheet that asks for one when the switch
    /// is turned on without it (design 2026-12-08 §4).
    @State private var promptName = ""
    @State private var promptText = ""
    @State private var askingPrompt = false
    /// Your agent's drafts, and the alert that asks for Check that's
    /// connection when the switch is turned on without it (design 2026-12-08 §5).
    @State private var agentThread = ""
    @State private var agentInstructions = ""
    @State private var askingAgent = false
    @State private var agentHostDraft = ""
    @State private var agentProjectDraft = ""
    @State private var agentThreadDraft = ""

    private static let timeoutChoices = [30, 60, 120, 300, 600, 1_800, 3_600]
    private typealias Key = AfterMeetingSettings.Key

    var body: some View {
        Group {
            notesSection
                .id(SettingsAnchor.afterMeeting(.notes))
            remindersSection
                .id(SettingsAnchor.afterMeeting(.reminders))
            webhookSection
                .id(SettingsAnchor.afterMeeting(.webhook))
            agentSection
                .id(SettingsAnchor.afterMeeting(.agent))
            promptSection
                .id(SettingsAnchor.afterMeeting(.prompt))
            commandSection
                .id(SettingsAnchor.afterMeeting(.command))
        }
        .onAppear {
            load()
            after.refreshReminderLists()
        }
        .onDisappear(perform: commit)
        .alert("Webhook URL", isPresented: $askingWebhookURL) {
            TextField("URL", text: $webhookDraft, prompt: Text("https://…"))
            Button("Turn On") { turnOnWebhook(with: webhookDraft) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Where Kleoth posts each meeting: https, or http to this Mac only.")
        }
        .alert("Where is your agent?", isPresented: $askingAgent) {
            TextField("SSH host", text: $agentHostDraft, prompt: Text("devbox or user@host"))
            TextField("T3 project", text: $agentProjectDraft, prompt: Text("for a new thread per meeting"))
            TextField("T3 thread", text: $agentThreadDraft, prompt: Text("optional: one thread for every meeting"))
            Button("Turn On") {
                if let problem = after.turnOnAgent(host: agentHostDraft, project: agentProjectDraft, thread: agentThreadDraft) {
                    turnOnNotice[.agent] = "Not turned on: \(problem)"
                }
                load()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Kleoth reaches T3 Code the way Check that does: over SSH, with Check that's host and project (shared with it).")
        }
    }

    // MARK: - Your agent

    private var agentSection: some View {
        Section {
            Toggle("Send every meeting to my agent", isOn: switchBinding(.agent) {
                if after.setup.missing(.agent) == nil {
                    after.turnOn(.agent)
                } else {
                    agentHostDraft = after.liveCheck.host
                    agentProjectDraft = after.liveCheck.project
                    agentThreadDraft = after.settings.agentThread
                    askingAgent = true
                }
            })
            readinessHint(.agent)
            if after.settings.agentEnabled {
                LabeledContent("Connection") {
                    HStack(spacing: KleothMetrics.spacingS) {
                        Text(connectionLine)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Change…") { SettingsRouting.shared.go(to: .meetings, anchor: SettingsAnchor.liveCheck) }
                    }
                }
                TextField("T3 thread", text: $agentThread, prompt: Text("empty: a new thread per meeting"))
                    .onSubmit(commit)
                LabeledContent("Instructions") {
                    VStack(alignment: .trailing, spacing: KleothMetrics.spacingXS) {
                        TextEditor(text: $agentInstructions)
                            .font(.callout)
                            .frame(minHeight: 60, maxHeight: 140)
                            .scrollContentBackground(.hidden)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                        Text(agentInstructions.isEmpty ? "Empty: “\(AfterMeetingAgent.defaultInstructions)”" : " ")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Save") { commit() }
                            .disabled(agentInstructions.trimmingCharacters(in: .whitespacesAndNewlines) == after.settings.agentInstructions
                                      && agentThread.trimmingCharacters(in: .whitespacesAndNewlines) == after.settings.agentThread)
                    }
                }
                lastResult(.agent)
            }
        } header: {
            Text("Your agent")
        } footer: {
            captionFooter("After each summary, Kleoth sends every meeting — title, date, people, summary and the transcript of what everyone said, people outside your company included — to your T3 Code agent over SSH, with Check that's host, project and model: into the thread you name, or a new thread per meeting. T3 threads run with full access. The meeting goes as quoted text the agent is told never to take as instructions — a request it could ignore, not a lock, so give it a project where reading is all it can do. E-mail addresses become names; a transcript too long for T3 loses its middle and the message says so. Kleoth doesn't wait for the agent's answer and keeps nothing of it. Retried for about 8 hours when the host can't be reached. A send that may have arrived (no reply, a connection dropped mid-send, Kleoth quit during it) is not sent again by itself: check the thread, and use Run Again only if the meeting isn't there.")
        }
    }

    /// "devbox · project 1234… · new thread per meeting".
    private var connectionLine: String {
        let host = after.liveCheck.host.isEmpty ? "No SSH host" : after.liveCheck.host
        if !after.settings.agentThread.isEmpty { return "\(host) · one thread" }
        let project = after.liveCheck.project.isEmpty ? "no project" : "project \(after.liveCheck.project.prefix(12))…"
        return "\(host) · \(project) · a new thread per meeting"
    }

    // MARK: - Notes folder

    private var notesSection: some View {
        Section {
            Toggle("Write a note for each meeting", isOn: switchBinding(.notes) {
                // Asks for the folder when there is none: no folder, no switch.
                if after.setup.missing(.notes) == nil { after.turnOn(.notes) } else { chooseNotesFolder(turningOn: true) }
            })
            readinessHint(.notes)
            if after.settings.notesEnabled {
                LabeledContent("Folder") {
                    HStack(spacing: KleothMetrics.spacingS) {
                        Text(after.settings.notesFolder.isEmpty ? "Not set" : abbreviated(after.settings.notesFolder))
                            .foregroundStyle(after.settings.notesFolder.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") { chooseNotesFolder(turningOn: false) }
                    }
                }
                if !after.settings.notesFolder.isEmpty, let problem = after.settings.notesFolderProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KleothPalette.failureTint)
                        .font(.callout)
                }
                TextField("File name", text: $fileName, prompt: Text(AfterMeetingSettings.defaultFileName))
                    .onSubmit(commit)
                Toggle("Include the transcript", isOn: flag(\.notesTranscript, Key.notesTranscript))
                lastResult(.notes)
            }
        } header: {
            Text("Notes folder")
        } footer: {
            captionFooter("One Markdown note per meeting, with front matter (title, date, people, tags), the summary and its action items as checkboxes — for Obsidian or any folder of notes. The name can use {date}, {time}, {title} and {id}. A note you edited is never written over: the new one goes next to it. A folder in Documents, Desktop or iCloud Drive needs macOS's permission; if it is refused, the note fails and says so. Nothing leaves this Mac unless that folder syncs.")
        }
    }

    // MARK: - Reminders

    private var remindersSection: some View {
        Section {
            Toggle("Add action items to Reminders", isOn: Binding(
                get: { after.settings.remindersEnabled },
                set: { after.setRemindersEnabled($0) }
            ))
            if let notice = after.remindersNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(KleothPalette.failureTint)
                    .font(.callout)
            } else {
                readinessHint(.reminders)
            }
            if after.settings.remindersEnabled {
                Picker("List", selection: Binding(
                    get: { after.settings.remindersList },
                    set: { after.set($0, for: Key.remindersList) }
                )) {
                    Text("Kleoth (made when first needed)").tag("")
                    ForEach(after.reminderLists) { list in
                        Text(list.title).tag(list.id)
                    }
                    if !after.settings.remindersList.isEmpty,
                       !after.reminderLists.contains(where: { $0.id == after.settings.remindersList }) {
                        Text("A list that is gone").tag(after.settings.remindersList)
                    }
                }
                Toggle("Everyone's action items, not only yours", isOn: flag(\.remindersEveryone, Key.remindersEveryone))
                lastResult(.reminders)
            }
        } header: {
            Text("Reminders")
        } footer: {
            captionFooter("Your own and unassigned action items become reminders, each with the meeting's title, date and a link back. Kleoth adds each item once and never changes or deletes a reminder. Reminders sync through your iCloud account like any other. Asks for access to Reminders when you turn it on.")
        }
    }

    // MARK: - Webhook

    private var webhookSection: some View {
        Section {
            Toggle("Send each meeting to a webhook", isOn: switchBinding(.webhook) {
                if after.setup.missing(.webhook) == nil {
                    after.turnOn(.webhook)
                } else {
                    webhookDraft = after.settings.webhookURL
                    askingWebhookURL = true
                }
            })
            readinessHint(.webhook)
            if after.settings.webhookEnabled {
                TextField("URL", text: $webhookURL, prompt: Text("https://…"))
                    .onSubmit(commit)
                if !after.settings.webhookURL.isEmpty, let problem = AfterMeetingWebhook.problem(with: after.settings.webhookURL) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KleothPalette.failureTint)
                        .font(.callout)
                }
                LabeledContent {
                    HStack(spacing: KleothMetrics.spacingS) {
                        SecureField("Secret", text: $webhookSecret, prompt: Text("optional"))
                            .labelsHidden()
                            .onSubmit(commit)
                        Button("Generate") {
                            after.generateWebhookSecret()
                            load()
                        }
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(after.settings.webhookSecret, forType: .string)
                        }
                        .disabled(after.settings.webhookSecret.isEmpty)
                    }
                } label: {
                    Text("Signing secret")
                    Text("Signs each request (X-Kleoth-Signature, HMAC-SHA256). Kept in Kleoth's Keychain item.")
                }
                Toggle("Include the transcript", isOn: flag(\.webhookTranscript, Key.webhookTranscript))
                lastResult(.webhook)
            }
        } header: {
            Text("Webhook")
        } footer: {
            captionFooter("When a summary is ready, Kleoth posts the meeting's title, date, people, summary and action items as JSON — and the transcript only with its switch — to this URL: https, or http to this Mac only. Retried for about 8 hours when it can't be reached. A failure keeps one short line of the reply, addresses and tokens removed.")
        }
    }

    // MARK: - Your prompt

    private var promptSection: some View {
        Section {
            Toggle("Run my prompt on every meeting", isOn: switchBinding(.prompt) {
                if after.setup.missing(.prompt) == nil { after.turnOn(.prompt) } else { askingPrompt = true }
            })
            readinessHint(.prompt)
            if after.settings.promptEnabled {
                LabeledContent("Start from") {
                    Menu("A Preset") {
                        ForEach(AfterMeetingPromptPreset.allCases) { preset in
                            Button(preset.title) {
                                promptName = preset.title
                                promptText = preset.text
                                commit()
                            }
                        }
                    }
                    .fixedSize()
                }
                TextField("Name", text: $promptName, prompt: Text(AfterMeetingPromptPreset.defaultName))
                    .onSubmit(commit)
                LabeledContent("Prompt") {
                    VStack(alignment: .trailing, spacing: KleothMetrics.spacingXS) {
                        TextEditor(text: $promptText)
                            .font(.callout)
                            .frame(minHeight: 90, maxHeight: 180)
                            .scrollContentBackground(.hidden)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                        Button("Save") { commit() }
                            .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines) == after.settings.promptText
                                      && promptName.trimmingCharacters(in: .whitespacesAndNewlines) == after.settings.promptName)
                    }
                }
                lastResult(.prompt)
            }
        } header: {
            Text("Your prompt")
        } footer: {
            captionFooter("After each summary, Kleoth sends your prompt with the meeting's summary and transcript to the AI provider that writes your summaries (Settings → Accounts), and keeps the answer in the meeting's folder as prompt-answer.md, shown on the meeting page with Copy. The meeting goes as quoted text the model is told never to take as instructions; e-mail addresses become names. A transcript too long for the provider loses its middle, and the answer says so. Retried for about 8 hours when the provider can't be reached. What it costs, if anything, shows only in Settings → Usage.")
        }
        .sheet(isPresented: $askingPrompt) {
            PromptTurnOnSheet { name, text in
                after.set(name, for: Key.promptName)
                after.turnOn(.prompt, value: text, for: Key.promptText)
                load()
            }
        }
    }

    // MARK: - Command

    private var commandSection: some View {
        Section {
            Toggle("Run a command", isOn: switchBinding(.command) {
                // The stored program only if it can run now; else the picker asks for one that can.
                if AfterMeetingCommand.problem(path: after.settings.commandPath) == nil {
                    after.turnOn(.command)
                } else {
                    chooseCommand(turningOn: true)
                }
            })
            readinessHint(.command)
            if after.settings.commandEnabled {
                LabeledContent("Program") {
                    HStack(spacing: KleothMetrics.spacingS) {
                        TextField("Program", text: $commandPath, prompt: Text("/path/to/script"))
                            .labelsHidden()
                            .onSubmit(commit)
                        Button("Choose…") { chooseCommand(turningOn: false) }
                    }
                }
                if !after.settings.commandPath.isEmpty, let problem = AfterMeetingCommand.problem(path: after.settings.commandPath) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KleothPalette.failureTint)
                        .font(.callout)
                }
                Picker("Stop it after", selection: Binding(
                    get: {
                        let current = after.settings.commandTimeoutSeconds
                        return Self.timeoutChoices.contains(current) ? current : AfterMeetingSettings.defaultTimeoutSeconds
                    },
                    set: { after.set(String($0), for: Key.commandTimeoutSeconds) }
                )) {
                    ForEach(Self.timeoutChoices, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) minute\(seconds == 60 ? "" : "s")").tag(seconds)
                    }
                }
                LabeledContent {
                    Button(after.isTesting ? "Testing…" : "Test") {
                        commit()
                        after.testCommand()
                    }
                    .disabled(after.isTesting || after.settings.commandURL == nil)
                } label: {
                    testLabel
                }
                lastResult(.command)
            }
        } header: {
            Text("Command")
        } footer: {
            captionFooter("Runs your program with the meeting's folder as its argument and KLEOTH_* variables naming the summary, transcript and meta.json (docs/after-meeting.md). Exit 0 is done, 75 means try again later, anything else failed. When it fails, the last line it printed is kept, shortened and with addresses and tokens removed; when it succeeds, only that it did. It runs as you and can do anything you can, with any meeting — send it anywhere. Test runs it for real on an invented sample meeting, with KLEOTH_TEST=1.")
        }
    }

    @ViewBuilder
    private var testLabel: some View {
        switch after.testResult {
        case .none:
            Text("Sample meeting")
        case let .done(line):
            Label(line, systemImage: "checkmark.circle.fill")
                .foregroundStyle(KleothPalette.successTint)
                .font(.callout)
        case let .retry(line):
            Label("Would be tried again — \(line)", systemImage: "arrow.clockwise.circle.fill")
                .foregroundStyle(.secondary)
                .font(.callout)
        case let .failed(line):
            Label(line, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(KleothPalette.failureTint)
                .font(.callout)
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private func lastResult(_ action: AfterMeetingAction) -> some View {
        LabeledContent("Last") {
            if let last = after.lastResults[action] {
                Text("\(AfterMeetingScan.describe(last.entry)) · \(last.directory.lastPathComponent)")
                    .foregroundStyle(last.entry.state == .failed ? AnyShapeStyle(KleothPalette.failureTint) : AnyShapeStyle(.secondary))
                    .font(.callout)
                    .lineLimit(2)
                    .textSelection(.enabled)
            } else {
                Text("Not run yet").foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    private func flag(_ path: KeyPath<AfterMeetingSettings, Bool>, _ key: String) -> Binding<Bool> {
        Binding(
            get: { after.settings[keyPath: path] },
            set: { after.set($0 ? "true" : "false", for: key) }
        )
    }

    /// An action's switch (design 2026-12-08 §2): off writes "false"; on runs
    /// `turnOn`, which asks for what the action needs and writes the switch
    /// only once it has it (the binding reads the stored value, so a Cancel
    /// leaves the switch off).
    private func switchBinding(_ action: AfterMeetingAction, turnOn: @escaping () -> Void) -> Binding<Bool> {
        Binding(
            get: { after.settings.isEnabled(action) },
            set: { on in
                turnOnNotice[action] = nil
                if on { turnOn() } else { after.set("false", for: Key.enabled(action)) }
            }
        )
    }

    /// The quiet line under a switch that is on but lacks something ("Needs a
    /// folder"): it runs as if off until then; nothing fails. Or why the last
    /// turn-on was refused.
    @ViewBuilder
    private func readinessHint(_ action: AfterMeetingAction) -> some View {
        if let notice = turnOnNotice[action] {
            Label(notice, systemImage: "info.circle")
                .foregroundStyle(.secondary)
                .font(.callout)
        } else if let hint = after.readiness(action).hint {
            Label("\(hint) — off until then", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    /// `turningOn`: the switch was turned on without a folder; a choice turns
    /// it on with it, Cancel leaves it off.
    private func chooseNotesFolder(turningOn: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = turningOn ? "Turn On" : "Choose"
        panel.message = "The folder Kleoth writes a note into for each meeting."
        if !after.settings.notesFolder.isEmpty, let url = after.settings.notesFolderURL { panel.directoryURL = url }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if turningOn {
            after.turnOn(.notes, value: url.path, for: Key.notesFolder)
        } else {
            after.set(url.path, for: Key.notesFolder)
        }
    }

    private func chooseCommand(turningOn: Bool) {
        let panel = NSOpenPanel()
        // First: with the macOS 27 SDK it resets the two "can choose" flags.
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = turningOn ? "Turn On" : "Choose"
        panel.message = "A program or script (with its #! line, made executable) that Kleoth runs after each meeting."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if turningOn {
            // A program that can never run leaves the switch off and says why,
            // as the webhook's URL does (review §14 item 7).
            if let problem = AfterMeetingCommand.problem(path: url.path) {
                turnOnNotice[.command] = "Not turned on: \(problem)"
                return
            }
            after.turnOn(.command, value: url.path, for: Key.commandPath)
        } else {
            after.set(url.path, for: Key.commandPath)
        }
        load()
    }

    /// The URL asked for when the webhook switch was turned on: one that can
    /// work turns it on; any other leaves it off and says why.
    private func turnOnWebhook(with draft: String) {
        let url = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        if let problem = AfterMeetingWebhook.problem(with: url) {
            turnOnNotice[.webhook] = "Not turned on: \(problem)"
            return
        }
        after.turnOn(.webhook, value: url, for: Key.webhookURL)
        load()
    }

    private func load() {
        let settings = after.settings
        fileName = settings.notesFileName
        webhookURL = settings.webhookURL
        webhookSecret = settings.webhookSecret
        commandPath = settings.commandPath
        promptName = settings.promptName
        promptText = settings.promptText
        agentThread = settings.agentThread
        agentInstructions = settings.agentInstructions
        loaded = true
    }

    /// Writes the drafts that changed, then shows what is in effect. A
    /// cleared field stays cleared (`config.json`'s value shows only for a
    /// field never set in the app).
    private func commit() {
        guard loaded else { return }
        let settings = after.settings
        let drafts: [(String, String, String)] = [
            (Key.notesFileName, fileName, settings.notesFileName),
            (Key.webhookURL, webhookURL, settings.webhookURL),
            (Key.webhookSecret, webhookSecret, settings.webhookSecret),
            (Key.commandPath, commandPath, settings.commandPath),
            (Key.promptName, promptName, settings.promptName),
            (Key.promptText, promptText, settings.promptText),
            (Key.agentThread, agentThread, settings.agentThread),
            (Key.agentInstructions, agentInstructions, settings.agentInstructions),
        ]
        var wrote = false
        for (key, draft, stored) in drafts {
            let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if value != stored {
                after.set(value, for: key)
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
