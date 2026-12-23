import AppKit
import KleothCore
import SwiftUI

// MARK: - The frame

/// One frame for the sheets that edit a feature's values: what it does, its
/// fields, why it can't be saved, Cancel and Save (Turn On when a switch asked
/// for the values). Cancel and a problem leave everything as it was, the switch too.
struct SettingsDraftSheet<Draft: SettingsDraft, Fields: View>: View {
    private let title: String
    private let lines: (Draft) -> [String]
    private let save: ([SettingsChange]) -> Void
    private let fields: (Binding<Draft>, Draft) -> Fields
    @State private var state: SettingsSheetState<Draft>
    @Environment(\.dismiss) private var dismiss

    /// `lines` say what is sent to whom and follow what is typed. `save` gets
    /// the changed fields only. `fields` also gets the values the sheet opened with.
    init(
        _ title: String, state: SettingsSheetState<Draft>, lines: @escaping (Draft) -> [String],
        save: @escaping ([SettingsChange]) -> Void, @ViewBuilder fields: @escaping (Binding<Draft>, Draft) -> Fields
    ) {
        self.title = title
        self.lines = lines
        self.save = save
        self.fields = fields
        _state = State(initialValue: state)
    }

    var body: some View {
        SettingsSheetBody(title, lines: lines(state.draft)) {
            fields($state.draft, state.loaded)
        } footer: {
            if let problem = state.problem {
                if state.isWrong {
                    KleothStatusLabel(problem, systemImage: "exclamationmark.triangle.fill", tone: .failure)
                } else {
                    Text(problem).foregroundStyle(.secondary)
                }
            }
        } buttons: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(state.turningOn ? "Turn On" : "Save") {
                let changes = state.changes
                if state.turningOn || !changes.isEmpty { save(changes) }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!state.canSave)
        }
        .holdsSettingsPage()
    }
}

/// Title, lines, content, and a row with a remark and the buttons.
struct SettingsSheetBody<Content: View, Footer: View, Buttons: View>: View {
    private let title: String
    private let lines: [String]
    private let content: Content
    private let footer: Footer
    private let buttons: Buttons

    init(
        _ title: String, lines: [String], @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer, @ViewBuilder buttons: () -> Buttons
    ) {
        self.title = title
        self.lines = lines
        self.content = content()
        self.footer = footer()
        self.buttons = buttons()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                Text(title).font(KleothFont.section)
                    .accessibilityAddTraits(.isHeader)
                ForEach(lines, id: \.self) { line in
                    Text(line).font(KleothFont.small).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                footer
                    .font(KleothFont.small)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: KleothMetrics.spacingM)
                buttons
            }
        }
        .padding(KleothMetrics.spacingL)
        .frame(width: 540)
        .background(SheetWindowReader { $0.preventsApplicationTerminationWhenModal = false })
    }
}

extension View {
    /// The rows of a sheet: the system's columns, as high as they need to be.
    func settingsSheetForm() -> some View {
        formStyle(.columns)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Several lines of text, as in a text field.
struct SettingsTextArea: View {
    let title: String
    @Binding var text: String
    var minHeight: CGFloat
    var isMonospaced = false

    var body: some View {
        TextEditor(text: $text)
            .font(isMonospaced ? .body.monospaced() : .body)
            .multilineTextAlignment(.leading)
            .frame(height: minHeight)
            .scrollContentBackground(.hidden)
            .padding(KleothMetrics.spacingXS)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(KleothPalette.hairlineStroke, lineWidth: KleothMetrics.hairline))
            .accessibilityLabel(title)
            // The row's label goes beside the first line, not above the box.
            .alignmentGuide(.firstTextBaseline) { _ in 17 }
    }
}

/// A time, among `offered` and the one the sheet opened with.
struct SettingsSecondsPicker: View {
    let title: String
    let offered: [Int]
    let stored: Int
    /// What 0 means, where it is offered.
    var zero = ""
    @Binding var seconds: Int

    var body: some View {
        Picker(title, selection: $seconds) {
            ForEach(SettingsSeconds.choices(offered, stored: stored), id: \.self) { value in
                Text(value == 0 ? zero : SettingsSeconds.name(value)).tag(value)
            }
        }
        .fixedSize()
    }
}

// MARK: - An open sheet

private extension View {
    /// While the sheet shows, a request for another page waits: following it
    /// would drop what was typed.
    func holdsSettingsPage() -> some View { modifier(HoldsSettingsPage()) }
}

private struct HoldsSettingsPage: ViewModifier {
    /// The sheet that set the flag: one that ends late doesn't clear it for the next.
    @MainActor private static var holder: UUID?
    @State private var id = UUID()
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .onAppear {
                Self.holder = id
                SettingsRouting.shared.sheetIsOpen = true
            }
            .onDisappear(perform: release)
            // SwiftUI may keep a dismissed sheet's views without `onDisappear`
            // (seen on macOS 26), and closing the window leaves its sheet open.
            .background(SheetWindowReader(ended: release, parentClosed: { dismiss() }))
    }

    private func release() {
        guard Self.holder == id else { return }
        Self.holder = nil
        SettingsRouting.shared.sheetIsOpen = false
    }
}

/// Tells about the window a sheet is in.
private struct SheetWindowReader: NSViewRepresentable {
    var found: (NSWindow) -> Void = { _ in }
    var ended: () -> Void = {}
    var parentClosed: () -> Void = {}

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.actions = self }

    final class Reader: NSView {
        var actions = SheetWindowReader()
        private var isSheet = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            actions.found(window)
            let center = NotificationCenter.default
            center.removeObserver(self)
            center.addObserver(self, selector: #selector(sheetBegins), name: NSWindow.willBeginSheetNotification, object: nil)
            center.addObserver(self, selector: #selector(sheetEnded), name: NSWindow.didEndSheetNotification, object: nil)
            center.addObserver(self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: nil)
        }

        // These two come for every window's sheets, and a turn before
        // `sheetParent` says so.
        @objc private func sheetBegins(_ note: Notification) {
            DispatchQueue.main.async { [weak self] in
                if self?.window?.sheetParent != nil { self?.isSheet = true }
            }
        }

        @objc private func sheetEnded(_ note: Notification) {
            // Holds the view until then: the sheet may let go of it.
            DispatchQueue.main.async { [self] in
                guard isSheet, window?.sheetParent == nil else { return }
                isSheet = false
                actions.ended()
            }
        }

        @objc private func windowCloses(_ note: Notification) {
            guard let parent = window?.sheetParent, note.object as? NSWindow === parent else { return }
            actions.parentClosed()
            actions.ended()
        }
    }
}

// MARK: - Webhook

/// The webhook's address, its secret and whether the transcript goes along.
struct WebhookSheet: View {
    let turningOn: Bool
    @EnvironmentObject private var after: AfterMeetingController

    init(turningOn: Bool) { self.turningOn = turningOn }

    var body: some View {
        WebhookForm(state: SettingsSheetState(WebhookDraft(after.settings), turningOn: turningOn)) {
            after.save($0, turningOn: turningOn ? .webhook : nil)
        }
    }
}

struct WebhookForm: View {
    let state: SettingsSheetState<WebhookDraft>
    let save: ([SettingsChange]) -> Void

    var body: some View {
        SettingsDraftSheet("Webhook", state: state, lines: { [SettingsText.webhook(transcript: $0.transcript)] }, save: save) { draft, _ in
            Form {
                LabeledContent("URL") {
                    VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                        TextField("URL", text: draft.url, prompt: Text("https://…"))
                            .labelsHidden()
                        Text(SettingsText.webhookAddress).font(KleothFont.small).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Signing secret") {
                    VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                        HStack(spacing: KleothMetrics.spacingS) {
                            SecureField("Signing secret", text: draft.secret, prompt: Text("optional"))
                                .labelsHidden()
                            Button("Generate") {
                                if let secret = AfterMeetingController.newWebhookSecret() { draft.wrappedValue.secret = secret }
                            }
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(draft.wrappedValue.secret, forType: .string)
                            }
                            .disabled(draft.wrappedValue.secret.isEmpty)
                        }
                        Text(SettingsText.webhookSecret).font(KleothFont.small).foregroundStyle(.secondary)
                    }
                }
                Toggle("Include the transcript", isOn: draft.transcript)
            }
            .settingsSheetForm()
        }
    }
}

// MARK: - Command

/// The program that runs after each meeting, and how long it may take.
struct CommandSheet: View {
    let turningOn: Bool
    @EnvironmentObject private var after: AfterMeetingController

    init(turningOn: Bool) { self.turningOn = turningOn }

    var body: some View {
        CommandForm(state: SettingsSheetState(CommandDraft(after.settings), turningOn: turningOn)) {
            after.save($0, turningOn: turningOn ? .command : nil)
        }
    }
}

struct CommandForm: View {
    let state: SettingsSheetState<CommandDraft>
    let save: ([SettingsChange]) -> Void

    var body: some View {
        SettingsDraftSheet("Command", state: state, lines: { _ in [SettingsText.command] }, save: save) { draft, loaded in
            Form {
                LabeledContent("Program") {
                    HStack(spacing: KleothMetrics.spacingS) {
                        TextField("Program", text: draft.path, prompt: Text("/path/to/script"))
                            .labelsHidden()
                        Button("Choose…") {
                            if let path = Self.chooseProgram() { draft.wrappedValue.path = path }
                        }
                    }
                }
                SettingsSecondsPicker(title: "Stop it after", offered: [30, 60, 120, 300, 600, 1_800, 3_600],
                                      stored: loaded.timeoutSeconds, seconds: draft.timeoutSeconds)
            }
            .settingsSheetForm()
        }
    }

    private static func chooseProgram() -> String? {
        let panel = NSOpenPanel()
        // First: with the macOS 27 SDK it resets the two "can choose" flags.
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Choose"
        panel.message = SettingsText.commandFile
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

// MARK: - Your prompt

/// The prompt that runs on every meeting, and the name of its answer.
struct PromptSheet: View {
    let turningOn: Bool
    @EnvironmentObject private var after: AfterMeetingController
    @EnvironmentObject private var controller: RecordingController

    init(turningOn: Bool) { self.turningOn = turningOn }

    var body: some View {
        PromptForm(state: SettingsSheetState(PromptDraft(after.settings), turningOn: turningOn), ai: controller.aiInUse(.summary)) {
            after.save($0, turningOn: turningOn ? .prompt : nil)
        }
    }
}

struct PromptForm: View {
    let state: SettingsSheetState<PromptDraft>
    let ai: AIInUse
    let save: ([SettingsChange]) -> Void

    var body: some View {
        SettingsDraftSheet("Your prompt", state: state, lines: { _ in [SettingsText.prompt(summaryAI: ai)] }, save: save) { draft, _ in
            Form {
                LabeledContent("Start from") {
                    Menu("A Preset") {
                        ForEach(AfterMeetingPromptPreset.allCases) { preset in
                            Button(preset.title) {
                                draft.wrappedValue.name = preset.title
                                draft.wrappedValue.text = preset.text
                            }
                        }
                    }
                    .fixedSize()
                }
                TextField("Name", text: draft.name, prompt: Text(AfterMeetingPromptPreset.defaultName))
                LabeledContent("Prompt") {
                    SettingsTextArea(title: "Prompt", text: draft.text, minHeight: 160)
                }
            }
            .settingsSheetForm()
        }
    }
}

// MARK: - The key dictation needs

/// Asks for an ElevenLabs key when dictation is turned on without one. The
/// field starts empty: a stored key is never shown.
struct ElevenLabsKeySheet: View {
    let turnOn: (String) -> Void
    @State private var key: String
    @Environment(\.dismiss) private var dismiss

    init(turnOn: @escaping (String) -> Void) { self.init(key: "", turnOn: turnOn) }

    /// `key`: what a demo picture shows as typed.
    init(key: String, turnOn: @escaping (String) -> Void) {
        self.turnOn = turnOn
        _key = State(initialValue: key)
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SettingsSheetBody("ElevenLabs API key", lines: [SettingsText.dictationTurnOn]) {
            Form {
                SecureField("API key", text: $key)
            }
            .settingsSheetForm()
        } footer: {
            Link("Get a key", destination: URL(string: "https://elevenlabs.io/app/settings/api-keys")!)
        } buttons: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Turn On") {
                turnOn(trimmed)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(trimmed.isEmpty)
        }
        .holdsSettingsPage()
    }
}
