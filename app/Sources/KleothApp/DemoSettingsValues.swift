import AppKit
import KleothCore
import SwiftUI

/// The user's stored values and the Settings window: what 0.10.0 stored is
/// shown, looking at it writes nothing, and what is typed is saved however the
/// field is left. On the real window, out of sight. Part of the `settings`
/// script; the store is the demo's own, in memory, and every value is invented.
extension DemoDirector {
    func checkSavedValues(show: (SettingsState) -> Void, inApp: (SettingsView) -> AnyView) async {
        let routing = SettingsRouting.shared
        let folder = DemoMode.outputDir
        func failed(_ message: String) -> Never {
            Self.report("settings failed: \(message)")
            exit(1)
        }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        /// Waits: a page, a sheet and a save each take a moment.
        func expect(_ what: String, _ isTrue: () -> Bool) async {
            for _ in 0..<200 where !isTrue() { await pause(10) }
            if !isTrue() { failed(what) }
        }
        func openWindow(on page: SettingsPage) async -> NSWindow {
            UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.storageKey)
            let size = CGSize(width: 780, height: 2_400)    // every row of a page
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = NSHostingView(rootView: inApp(SettingsView(height: size.height)))
            window.orderBack(nil)
            await pause(600)
            return window
        }
        func close(_ window: NSWindow) async {
            window.close()
            window.contentView = nil
            await pause(200)
        }
        func go(to page: SettingsPage, in window: NSWindow) async {
            routing.go(to: page)
            await expect("\(page.title) did not open") { UserDefaults.standard.string(forKey: SettingsPage.storageKey) == page.rawValue }
            await pause(600)
        }
        func stored(_ key: String) -> String? { Keychain.get(key) }

        // MARK: What 0.10.0 stored

        for (name, values) in Self.storedBy0100(folder: folder) {
            var state: SettingsState
            switch AIProvider(rawValue: values["ai_provider"] ?? "") {
            case .openRouter: state = .openRouter(folder: folder)
            case .localServer: state = .localServer(name, "http://gpu-box.example.test:11434/v1", folder: folder)
            default: state = .on(folder: folder)
            }
            let before = Set(Self.seed.keys).union(values.keys).map { ($0, Keychain.get($0) ?? "") }
            for (key, _) in before { Keychain.set(values[key] ?? "", key) }
            Keychain.flushWrites()
            Keychain.demoItem = nil
            guard let kept = AppConfig.demoStored else { return }
            state.name = name
            state.settings = kept.settings
            state.credentials = kept.credentials
            state.userName = values["user_name"] ?? ""
            show(state)

            let expected = Self.shown(values)
            let window = await openWindow(on: .overview)
            for page in SettingsPage.allCases {
                await go(to: page, in: window)
                check(expected.pages[page] ?? .init(), in: window.contentView, "\(name), \(page.title)")
            }
            for (title, sheet, controls) in expected.sheets {
                routing.open(sheet)
                await expect("\(name), \(title): the sheet did not open") { window.attachedSheet != nil }
                window.attachedSheet?.alphaValue = 0
                await pause(300)
                check(controls, in: window.attachedSheet?.contentView, "\(name), \(title)")
                routing.sheet = nil
                await expect("\(name), \(title): the sheet stays") { window.attachedSheet == nil }
            }
            await close(window)

            Keychain.flushWrites()
            if Keychain.demoItem != nil { failed("\(name): looking at Settings wrote the settings") }
            for (key, value) in values where stored(key) != value { failed("\(name): \(key) is not what was stored") }
            for (key, value) in before { Keychain.set(value, key) }
        }

        // MARK: What is typed

        func field<Field: NSTextField>(_ type: Field.Type, holding text: String, in window: NSWindow) -> Field {
            guard let field = Self.views(type, in: window.contentView).first(where: { $0.isEditable && $0.stringValue == text }) else {
                failed("no field to type in")
            }
            return field
        }
        func type(_ text: String, into field: NSTextField, in window: NSWindow) async {
            window.makeFirstResponder(field)
            await pause(100)
            guard let editor = field.currentEditor() as? NSTextView else { failed("a field can't be typed in") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await pause(200)
        }
        var onCodex = SettingsState.on(folder: folder)
        onCodex.settings.providerSettings.pick = .codex
        onCodex.status = SettingsState.status(
            summary: .success(.init(provider: .codex, model: "", fellThroughFrom: nil)), dictation: onCodex.status.dictation,
            [.codex: .available(detail: "Codex 0.153.4 · signed in"), .claudeCode: .available(detail: "Claude Code 2.1.0 · signed in")])
        var state = onCodex
        show(state)
        var window = await openWindow(on: .general)
        await type("Robin", into: field(NSTextField.self, holding: state.userName, in: window), in: window)
        if stored("user_name") == "Robin" { failed("a keystroke writes the settings") }
        window.makeFirstResponder(nil)
        await expect("a name typed is not saved when the field loses the focus") { stored("user_name") == "Robin" }

        await go(to: .aiAndKeys, in: window)
        await type("invented-eleven", into: field(NSSecureTextField.self, holding: "invented-key", in: window), in: window)
        await go(to: .summaries, in: window)
        await expect("a key typed is not saved when the page changes") { stored("elevenlabs_api_key") == "invented-eleven" }

        // Codex writes; its model is typed, then Claude Code takes over.
        await type("invented-model", into: field(NSTextField.self, holding: "", in: window), in: window)
        show(.on(folder: folder))
        await expect("a model typed is not saved for its AI when another takes over") {
            ProviderSettings.parseModels(stored("ai_models") ?? "")[.codex]?[.summary] == "invented-model"
        }
        if ProviderSettings.parseModels(stored("ai_models") ?? "")[.claudeCode] != nil { failed("a model typed for Codex went to Claude Code") }

        await go(to: .aiAndKeys, in: window)
        await type("invented-router", into: Self.views(NSSecureTextField.self, in: window.contentView).last ?? NSTextField(), in: window)
        await close(window)
        await expect("a key typed is not saved when the window closes") { stored("openrouter_api_key") == "invented-router" }

        // Saved with Return, then taken back without: the empty field is what counts.
        func submit(_ field: NSTextField) async {
            (field.currentEditor() as? NSTextView)?.insertNewline(nil)
            await pause(300)
        }
        func model(_ key: String) -> String {
            key == "ai_models" ? ProviderSettings.parseModels(stored(key) ?? "")[.codex]?[.summary] ?? ""
                : CoverSettings.parseModels(stored(key) ?? "")[.openRouter] ?? ""
        }
        for key in ["ai_models", "cover_models"] { Keychain.delete(key) }
        state = onCodex
        show(state)
        window = await openWindow(on: .summaries)
        for key in ["ai_models", "cover_models"] {
            let field = field(NSTextField.self, holding: "", in: window)
            await type("invented-\(key)", into: field, in: window)
            await submit(field)
            await expect("Return does not save a model (\(key))") { model(key) == "invented-\(key)" }
        }
        for key in ["ai_models", "cover_models"] {
            await type("", into: field(NSTextField.self, holding: "invented-\(key)", in: window), in: window)
        }
        await close(window)
        for key in ["ai_models", "cover_models"] {
            await expect("a model saved with Return can't be taken back (\(key))") { model(key).isEmpty }
        }

        // An address that can't be used changes nothing, and the page says so.
        show(.localServer("this Mac", "http://gpu-box.example.test:11434/v1", folder: folder))
        Keychain.set("http://gpu-box.example.test:11434/v1", "local_server_url")
        window = await openWindow(on: .aiAndKeys)
        await type("http://", into: field(NSTextField.self, holding: "http://gpu-box.example.test:11434/v1", in: window), in: window)
        window.makeFirstResponder(nil)
        await pause(300)
        check(Controls(words: [SettingsText.serverURLUnusable]), in: window.contentView, "an address that can't be used")
        await close(window)
        if stored("local_server_url") != "http://gpu-box.example.test:11434/v1" { failed("an address that can't be used replaced the stored one") }

        // MARK: Switches that ask for a value first

        func flip(_ index: Int, in window: NSWindow) async -> NSSwitch {
            let switches = Self.views(NSSwitch.self, in: window.contentView)
            guard switches.indices.contains(index) else { failed("no switch to click") }
            switches[index].performClick(nil)
            await expect("the switch opened no sheet") { window.attachedSheet != nil }
            window.attachedSheet?.alphaValue = 0
            await pause(300)
            return switches[index]
        }
        func press(_ key: String, in window: NSWindow) async {
            guard let sheet = window.attachedSheet, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53) else { return }
            _ = sheet.performKeyEquivalent(with: event)
            await expect("the sheet stays") { window.attachedSheet == nil && !routing.sheetIsOpen }
            await pause(300)
        }
        guard let dictation = DictationController.shared else { return }
        show(.off(folder: folder))
        for key in ["elevenlabs_api_key", "dictation_enabled"] { Keychain.delete(key) }
        window = await openWindow(on: .dictation)
        let toggle = await flip(0, in: window)
        await press("\u{1b}", in: window)
        if dictation.isEnabled || toggle.state != .off || stored("dictation_enabled") == "true" { failed("Cancel turned dictation on") }
        _ = await flip(0, in: window)
        guard let sheet = window.attachedSheet, let key = Self.views(NSSecureTextField.self, in: sheet.contentView).first else { failed("no field for the key") }
        await type("invented-eleven", into: key, in: sheet)
        await press("\r", in: window)
        if !dictation.isEnabled || stored("dictation_enabled") != "true" { failed("Turn On did not turn dictation on") }
        await close(window)
        if stored("elevenlabs_api_key") != "invented-eleven" { failed("the key given for dictation is gone") }

        for key in ["user_name", "elevenlabs_api_key", "openrouter_api_key", "ai_models", "cover_models", "local_server_url"] { Keychain.delete(key) }
        for (key, value) in Self.seed { Keychain.set(value, key) }
    }

    private static var seed: [String: String] { DemoMode.keychainSeed }
}

// MARK: - The values

extension DemoDirector {
    /// What a view shows of the values: the texts in its fields, the words it
    /// draws (a picked title, a count), and which switches and check boxes
    /// are on, in order.
    struct Controls {
        var texts: [String] = []
        var words: [String] = []
        /// nil: not looked at.
        var switches: [Bool]?
    }

    private func check(_ expected: Controls, in view: NSView?, _ place: String) {
        let texts = Self.views(NSTextField.self, in: view).filter(\.isEditable).map(\.stringValue)
            + Self.views(NSTextView.self, in: view).filter { $0.isEditable && !$0.isFieldEditor }.map(\.string)
        let words = expected.words.isEmpty ? "" : view.map { Self.words(in: $0).map(\.text).joined(separator: " | ") } ?? ""
        let switches = Self.views(NSControl.self, in: view).compactMap { control -> Bool? in
            if let toggle = control as? NSSwitch { return toggle.state == .on }
            guard let box = control as? NSButton, box.cell?.accessibilityRole() == .checkBox else { return nil }
            return box.state == .on
        }
        // In order: a host in the project's field is wrong too.
        if texts.filter(expected.texts.contains) != expected.texts {
            Self.report("settings failed: \(place): the fields hold \(texts), not \(expected.texts)")
            exit(1)
        }
        // A pop-up's arrows run into a short title in the picture, so the title it draws is asked for too.
        let picked = Self.views(NSPopUpButton.self, in: view).compactMap { $0.cell?.title }
        for word in expected.words where !picked.contains(word) && !words.contains(Self.asRead(word)) {
            Self.report("settings failed: \(place): no “\(word)” (picked: \(picked), read: \(words))")
            exit(1)
        }
        if let wanted = expected.switches, wanted != switches {
            Self.report("settings failed: \(place): the switches are \(switches), not \(wanted)")
            exit(1)
        }
    }

    static func views<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// Every key of 0.10.0, spelled out as it stored them: everything on,
    /// everything on with its extras off, and everything off with its values
    /// still there.
    static func storedBy0100(folder: URL) -> [(name: String, values: [String: String])] {
        let on = [
            "consent_acknowledged": "true", "onboarding_completed": "true", "user_name": "Dana",
            "elevenlabs_api_key": "invented-eleven", "openrouter_api_key": "invented-router",
            "output_dir": "/Volumes/invented/Meetings", "input_device": "invented-microphone",
            "default_model": "anthropic/claude-sonnet-4.6", "dictation_model": "google/gemini-3.5-flash",
            "transcription_language": "de", "auto_transcribe": "true", "personal_context": "true",
            "dictation_enabled": "true", "dictation_polish_always": "true", "dictation_context": "true",
            "ai_provider": "claude-code", "local_server_url": "http://gpu-box.example.test:11434/v1", "local_server_key": "invented-server",
            "ai_models": #"{"claude-code":{"dictation":"sonnet","summary":"opus"},"codex":{"summary":"invented-codex"},"local":{"dictation":"qwen3:14b","summary":"x/flux2-klein"}}"#,
            "cover_engine": "openrouter", "cover_automatic": "true", "cover_style": "film-poster",
            "cover_models": #"{"local":"invented-local-image","openrouter":"invented-router-image"}"#,
            "meeting_detection": "true", "meeting_detection_ignored": #"{"browser:com.example.browser":"Example Browser"}"#,
            "live_check": "true", "live_check_host": "devbox.example.test", "live_check_project": "0f3c1a52-invented",
            "live_check_provider": "invented-provider", "live_check_model": "invented-agent", "live_check_ssh_options": "-p 2222",
            "live_check_context_file": "~/notes/lighthouse.md", "live_check_window_seconds": "420", "live_check_card_seconds": "45",
            "live_check_deadline_seconds": "240", "live_check_prepare": "true", "live_check_background_transcription": "true",
            "after_meeting_notes": "true", "after_meeting_notes_folder": "/Volumes/invented/Notes",
            "after_meeting_notes_file_name": "{title} {date}", "after_meeting_notes_transcript": "true",
            "after_meeting_reminders": "true", "after_meeting_reminders_list": "list-1", "after_meeting_reminders_everyone": "true",
            "after_meeting_prompt": "true", "after_meeting_prompt_name": "Risks", "after_meeting_prompt_text": "List the risks.",
            "after_meeting_agent": "true", "after_meeting_agent_thread": "invented-thread",
            "after_meeting_agent_instructions": "File the decisions.",
            "after_meeting_webhook": "true", "after_meeting_webhook_url": "https://hooks.example.test/kleoth",
            "after_meeting_webhook_secret": "invented-secret", "after_meeting_webhook_transcript": "true",
            "after_meeting_command": "true", "after_meeting_command_path": "/usr/bin/true", "after_meeting_command_timeout_seconds": "90",
        ]
        func with(_ changes: [String: String]) -> [String: String] { on.merging(changes) { $1 } }
        let extrasOff = with([
            "ai_provider": "openrouter", "auto_transcribe": "false", "personal_context": "false", "dictation_polish_always": "false",
            "dictation_context": "false", "cover_engine": "local", "cover_automatic": "false", "cover_style": "random",
            "meeting_detection": "false", "live_check_prepare": "false", "live_check_background_transcription": "false",
            "after_meeting_notes_transcript": "false", "after_meeting_reminders_everyone": "false", "after_meeting_webhook_transcript": "false",
        ])
        // A field cleared in the app is a space.
        let off = with([
            "ai_provider": "local", "dictation_enabled": "false", "cover_engine": "off", "live_check": "false",
            "after_meeting_notes": "false", "after_meeting_reminders": "false", "after_meeting_prompt": "false", "after_meeting_agent": "false",
            "after_meeting_webhook": "false", "after_meeting_command": "false", "after_meeting_webhook_secret": " ", "after_meeting_agent_thread": " ",
        ])
        return [("0.10.0, all on", on), ("0.10.0, extras off", extrasOff), ("0.10.0, all off", off)]
    }

    /// Where each of `values` stands in the window.
    static func shown(_ values: [String: String]) -> (pages: [SettingsPage: Controls], sheets: [(String, AnyView, Controls)]) {
        func isOn(_ key: String) -> Bool { values[key] == "true" }
        func text(_ key: String) -> String { (values[key] ?? "").trimmingCharacters(in: .whitespaces) }
        func models(_ key: String, of owner: String, for job: String = "summary") -> String {
            let map = (try? JSONSerialization.jsonObject(with: Data(text(key).utf8))) as? [String: Any]
            return map?[owner] as? String ?? (map?[owner] as? [String: String])?[job] ?? ""
        }
        let (router, server) = (text("ai_provider") == "openrouter", text("ai_provider") == "local")
        let (covers, live) = (text("cover_engine"), isOn("live_check"))
        var pages: [SettingsPage: Controls] = [:]
        pages[.general] = Controls(texts: [text("user_name")], words: ["Not connected", "invented/Meetings"])
        pages[.meetings] = Controls(
            words: ["Example Browser", "German"] + (live ? [text("live_check_host")] : []),
            switches: [isOn("meeting_detection"), live] + (live ? [isOn("live_check_prepare"), isOn("live_check_background_transcription")] : [])
                + [isOn("auto_transcribe")])
        pages[.summaries] = Controls(
            texts: covers == "off" ? [] : [models("cover_models", of: covers)],
            words: [router ? text("default_model") : models("ai_models", of: text("ai_provider"))]
                + (covers == "off" ? ["Off"] : [text("cover_style") == "random" ? "Random for each meeting" : "Film poster"]),
            switches: [isOn("personal_context")] + (covers == "off" ? [] : [isOn("cover_automatic")]))
        pages[.dictation] = Controls(
            words: !isOn("dictation_enabled") ? []
                : [router ? text("dictation_model") : models("ai_models", of: text("ai_provider"), for: "dictation")],
            switches: isOn("dictation_enabled") ? [true, isOn("dictation_polish_always"), isOn("dictation_context")] : [false])
        pages[.aiAndKeys] = Controls(
            texts: (server || covers == "local" ? [text("local_server_url"), text("local_server_key")] : [])
                + [text("elevenlabs_api_key"), text("openrouter_api_key")],
            words: [router ? "OpenRouter" : server ? "Local server" : "Claude Code"])
        let after = isOn("after_meeting_notes")
        pages[.automations] = Controls(
            texts: after ? [text("after_meeting_notes_file_name")] : [],
            words: after ? ["invented/Notes", "Work", text("after_meeting_prompt_name"), "one thread", "hooks.example.test"] : [],
            switches: after ? [true, isOn("after_meeting_notes_transcript"), true, isOn("after_meeting_reminders_everyone"), true, true, true, true]
                : Array(repeating: false, count: 6))

        // With More open, which the sheet keeps closed.
        let (liveCheck, afterMeeting) = (LiveCheckController.sharedInstance().settings, AfterMeetingController.sharedInstance().settings)
        let connection = ["host", "project", "provider", "model", "ssh_options"].map { text("live_check_\($0)") }
        return (pages, [
            ("the agent", AnyView(AgentSheet(.checkThat, turningOn: false)), Controls(texts: connection + [text("live_check_context_file")])),
            ("the agent, More", AnyView(AgentForm(
                state: SettingsSheetState(AgentDraft(.checkThat, liveCheck: liveCheck, afterMeeting: afterMeeting), turningOn: false),
                background: false, showsMore: true, save: { _ in })), Controls(words: ["7 minutes", "45 seconds"])),
            ("the automation's agent", AnyView(AgentSheet(.automation, turningOn: false)),
             Controls(texts: connection + [text("after_meeting_agent_thread"), text("after_meeting_agent_instructions")])),
            ("the webhook", AnyView(WebhookSheet(turningOn: false)),
             Controls(texts: [text("after_meeting_webhook_url"), text("after_meeting_webhook_secret")], switches: [isOn("after_meeting_webhook_transcript")])),
            ("the command", AnyView(CommandSheet(turningOn: false)), Controls(texts: [text("after_meeting_command_path")], words: ["90 seconds"])),
            ("the prompt", AnyView(PromptSheet(turningOn: false)),
             Controls(texts: [text("after_meeting_prompt_name"), text("after_meeting_prompt_text")])),
        ])
    }
}
