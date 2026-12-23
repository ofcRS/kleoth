import AppKit
import KleothCore
import SwiftUI

/// Settings → Automations: what Kleoth does by itself after each summary. A box
/// per action with its switch, off by default; its details and its last result show
/// while it is on. What needs more than a line is in a sheet behind Edit….
struct SettingsAutomationsPage: View {
    @EnvironmentObject private var after: AfterMeetingController
    @EnvironmentObject private var controller: RecordingController

    @State private var fileName = ""
    /// Why the program chosen for the command can't run: the switch stays off.
    @State private var commandNotice: String?

    private typealias Key = AfterMeetingSettings.Key

    var body: some View {
        Group {
            Section {
                note
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    SettingsSectionTitle("After each summary")
                    Text(SettingsText.automations)
                        .font(KleothFont.small)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
            Section { reminders }
            Section { prompt }
            Section { agent }
            Section {
                webhook
            } header: {
                SettingsSectionTitle("For developers")
            }
            Section { command }
        }
        .onAppear {
            fileName = after.settings.notesFileName
            after.refreshReminderLists()
        }
        // A field that goes away with its page loses no focus.
        .onDisappear(perform: commitFileName)
    }

    // MARK: - After each summary

    @ViewBuilder
    private var note: some View {
        toggle(.notes, "Write a note for each meeting", SettingsText.note, help: SettingsHelp.note) {
            // No folder, no switch.
            if after.setup.missing(.notes) == nil { after.turnOn(.notes) } else { chooseNotesFolder(turningOn: true) }
        }
        hint(.notes)
        if after.settings.notesEnabled {
            LabeledContent("Folder") {
                HStack(spacing: KleothMetrics.spacingS) {
                    value((after.settings.notesFolder as NSString).abbreviatingWithTildeInPath)
                    Button("Choose…") { chooseNotesFolder(turningOn: false) }
                        .accessibilityLabel("Choose the notes folder")
                }
            }
            if !after.settings.notesFolder.isEmpty, let problem = after.settings.notesFolderProblem {
                KleothStatusLabel(problem, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                    .font(.callout)
            }
            SettingsField("File name", text: $fileName, prompt: AfterMeetingSettings.defaultFileName, commit: commitFileName)
            Toggle("Include the transcript", isOn: flag(\.notesTranscript, Key.notesTranscript))
            lastResult(.notes)
        }
    }

    @ViewBuilder
    private var reminders: some View {
        SettingsToggle(
            "Add tasks to Reminders", line: SettingsText.reminders(everyone: after.settings.remindersEveryone),
            isOn: Binding(get: { after.settings.remindersEnabled }, set: { after.setRemindersEnabled($0) }))
            .id(SettingsAnchor.automation(.reminders))
        if let notice = after.remindersNotice {
            KleothStatusLabel(notice, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                .font(.callout)
        } else {
            hint(.reminders)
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
            Toggle("Everyone's tasks, not only yours", isOn: flag(\.remindersEveryone, Key.remindersEveryone))
            lastResult(.reminders)
        }
    }

    @ViewBuilder
    private var prompt: some View {
        toggle(.prompt, "Run my prompt on every meeting", SettingsText.prompt(summaryAI: promptAI),
               help: SettingsHelp.prompt) {
            if after.setup.missing(.prompt) == nil { after.turnOn(.prompt) } else { open(PromptSheet(turningOn: true)) }
        }
        hint(.prompt)
        if after.settings.promptEnabled {
            details("Prompt", promptName, "the prompt") { open(PromptSheet(turningOn: false)) }
            lastResult(.prompt)
        }
    }

    /// Who the prompt's line names. The hint says that there is no AI, so the
    /// line doesn't say it again.
    private var promptAI: AIInUse {
        let ai = controller.aiInUse(.summary)
        let isInHint = after.settings.promptEnabled && after.setup.missing(.prompt) == nil
        return ai == .notSetUp && isInHint ? .unnamed : ai
    }

    /// Empty while there is no prompt to name.
    private var promptName: String {
        guard after.setup.missing(.prompt) == nil else { return "" }
        return after.settings.promptName.isEmpty ? AfterMeetingPromptPreset.defaultName : after.settings.promptName
    }

    @ViewBuilder
    private var agent: some View {
        toggle(.agent, "Send every meeting to my agent", SettingsText.agent, help: SettingsHelp.agent) {
            if after.setup.missing(.agent) == nil { after.turnOn(.agent) } else { open(AgentSheet(.automation, turningOn: true)) }
        }
        hint(.agent)
        if after.settings.agentEnabled {
            details("Connection", connection, "the agent") { open(AgentSheet(.automation, turningOn: false)) }
            lastResult(.agent)
        }
    }

    /// "devbox · project 1234… · a new thread per meeting".
    private var connection: String {
        let host = after.liveCheck.host.isEmpty ? "No SSH host" : after.liveCheck.host
        if !after.settings.agentThread.isEmpty { return "\(host) · one thread" }
        let project = after.liveCheck.project.isEmpty ? "no project" : "project \(after.liveCheck.project.prefix(12))…"
        return "\(host) · \(project) · a new thread per meeting"
    }

    // MARK: - For developers

    @ViewBuilder
    private var webhook: some View {
        toggle(.webhook, "Send each meeting to a webhook", SettingsText.webhook(transcript: after.settings.webhookTranscript)) {
            if after.setup.missing(.webhook) == nil { after.turnOn(.webhook) } else { open(WebhookSheet(turningOn: true)) }
        }
        hint(.webhook)
        if after.settings.webhookEnabled {
            details("Sent to", after.settings.webhookHost ?? "", "the webhook") { open(WebhookSheet(turningOn: false)) }
            lastResult(.webhook)
        }
    }

    @ViewBuilder
    private var command: some View {
        toggle(.command, "Run a command", SettingsText.command, help: SettingsHelp.command,
               extra: AnyView(Link("Everything a command gets", destination: SettingsHelp.commandGuide).font(KleothFont.small))) {
            // The stored program only if it can run now, else one that can.
            if AfterMeetingCommand.problem(path: after.settings.commandPath) == nil {
                after.turnOn(.command)
            } else {
                chooseCommand()
            }
        }
        if let commandNotice {
            Label(commandNotice, systemImage: "info.circle")
                .foregroundStyle(.secondary)
                .font(.callout)
        } else {
            hint(.command)
        }
        if after.settings.commandEnabled {
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingS) {
                    value((after.settings.commandPath as NSString).lastPathComponent)
                    Button(after.isTesting ? "Testing…" : "Test") { after.testCommand() }
                        .disabled(after.isTesting || after.settings.commandURL == nil)
                        .accessibilityLabel(after.isTesting ? "Testing the command" : "Test the command")
                    Button("Edit…") { open(CommandSheet(turningOn: false)) }
                        .accessibilityLabel("Edit the command")
                }
            } label: {
                Text("Program")
            }
            testResult
            lastResult(.command)
        }
    }

    @ViewBuilder
    private var testResult: some View {
        switch after.testResult {
        case .none:
            EmptyView()
        case let .done(line):
            KleothStatusLabel("Test: \(line)", systemImage: "checkmark.circle.fill", tone: .success)
                .font(.callout)
        case let .retry(line):
            Label("Test: would be tried again. \(line)", systemImage: "arrow.clockwise.circle.fill")
                .foregroundStyle(.secondary)
                .font(.callout)
        case let .failed(line):
            KleothStatusLabel("Test: \(line)", systemImage: "exclamationmark.triangle.fill", tone: .failure)
                .font(.callout)
        }
    }

    // MARK: - Pieces

    /// An action's switch. On runs `turnOn`, which asks for what the action
    /// lacks. The switch shows what is stored, so after Cancel it is off.
    private func toggle(
        _ action: AfterMeetingAction, _ title: String, _ line: String, help: String? = nil, extra: AnyView? = nil,
        turnOn: @escaping () -> Void
    ) -> some View {
        SettingsToggle(title, line: line, isOn: Binding(
            get: { after.settings.isEnabled(action) },
            set: { on in
                if action == .command { commandNotice = nil }
                if on { turnOn() } else { after.set("false", for: Key.enabled(action)) }
            }
        ), help: help.map { SettingsHelpPopover(about: title, text: $0, extra: extra) })
        .id(SettingsAnchor.automation(action))
    }

    /// What an action that is on still lacks.
    @ViewBuilder
    private func hint(_ action: AfterMeetingAction) -> some View {
        if let hint = after.setup.shownReadiness(action, hasAI: hasAI).hint {
            SettingsHint(hint, button: after.setup.missing(action) == nil
                ? ("Set Up…", { SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider) }) : nil)
        }
    }

    /// Whether something can write summaries; true while that is looked up.
    private var hasAI: Bool {
        if case .failure? = controller.providerStatus?.summary { return false }
        return true
    }

    private func details(_ title: String, _ text: String, _ what: String, edit: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            HStack(spacing: KleothMetrics.spacingS) {
                value(text)
                Button("Edit…", action: edit)
                    .accessibilityLabel("Edit \(what)")
            }
        }
    }

    private func value(_ text: String) -> some View {
        Text(text.isEmpty ? "Not set" : text)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func lastResult(_ action: AfterMeetingAction) -> some View {
        LabeledContent("Last") {
            if let last = after.lastResults[action] {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(meetingName(last.directory))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(last.directory.lastPathComponent)
                    Text(AfterMeetingScan.describe(last.entry))
                        .foregroundStyle(last.entry.state == .failed ? AnyShapeStyle(KleothPalette.failureText) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                .font(.callout)
            } else {
                Text("Not run yet").foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    /// The title History shows, from the list in memory: nothing is read here.
    private func meetingName(_ directory: URL) -> String {
        let id = directory.lastPathComponent
        return AfterMeetingScan.meetingName(
            title: controller.recentMeetings.first { $0.directory.lastPathComponent == id }?.title, folder: id)
    }

    private func flag(_ path: KeyPath<AfterMeetingSettings, Bool>, _ key: String) -> Binding<Bool> {
        Binding(
            get: { after.settings[keyPath: path] },
            set: { after.set($0 ? "true" : "false", for: key) }
        )
    }

    private func open(_ sheet: some View) { SettingsRouting.shared.open(sheet) }

    /// Writes the file name if it changed, then shows what is in effect.
    private func commitFileName() {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != after.settings.notesFileName else { return }
        after.set(name, for: Key.notesFileName)
        fileName = after.settings.notesFileName
    }

    /// `turningOn`: a choice also turns the switch on, Cancel leaves it off.
    private func chooseNotesFolder(turningOn: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = turningOn ? "Turn On" : "Choose"
        panel.message = SettingsText.noteFolder
        if !after.settings.notesFolder.isEmpty, let url = after.settings.notesFolderURL { panel.directoryURL = url }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if turningOn {
            after.turnOn(.notes, value: url.path, for: Key.notesFolder)
        } else {
            after.set(url.path, for: Key.notesFolder)
        }
    }

    /// Asks for the program and turns the command on. One that can never run
    /// leaves the switch off and says why.
    private func chooseCommand() {
        guard let path = CommandForm.chooseProgram(button: "Turn On") else { return }
        if let problem = AfterMeetingCommand.problem(path: path) {
            commandNotice = "Not turned on: \(problem)"
        } else {
            after.turnOn(.command, value: path, for: Key.commandPath)
        }
    }
}
