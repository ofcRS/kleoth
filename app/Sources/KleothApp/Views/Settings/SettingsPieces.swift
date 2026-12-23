import AppKit
import KleothCore
import SwiftUI

/// What the Settings pages are built from: titles, rows and the few rows two
/// pages share. Three sizes: 15 semibold for a section, 13 for a row, 12 for
/// the line under it (design `docs/plans/2026-12-23-redesign.md` §6.2).

/// A section's title.
struct SettingsSectionTitle: View {
    private let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(KleothFont.section)
            .foregroundStyle(.primary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row's title, and its line underneath.
struct SettingsRowLabel: View {
    private let title: String
    private let line: String?

    init(_ title: String, _ line: String? = nil) {
        self.title = title
        self.line = line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let line {
                Text(line)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A switch with its line, and "How this works" under it: beside the switch,
/// not in its label, where VoiceOver could not reach the link.
struct SettingsToggle: View {
    private let title: String
    private let line: String?
    @Binding private var isOn: Bool
    private let help: SettingsHelpPopover?

    init(_ title: String, line: String?, isOn: Binding<Bool>, help: SettingsHelpPopover? = nil) {
        self.title = title
        self.line = line
        _isOn = isOn
        self.help = help
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: $isOn) { SettingsRowLabel(title, line) }
            help
        }
    }
}

/// The link "How this works" and the text it opens, with an optional view
/// under the text. `about` names the row for VoiceOver.
struct SettingsHelpPopover: View {
    var about: String
    var text: String
    var extra: AnyView? = nil
    @State private var isShown = false

    var body: some View {
        Button("How this works") { isShown.toggle() }
            .buttonStyle(.link)
            .font(KleothFont.small)
            .accessibilityLabel("How this works: \(about)")
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                    Text(text)
                        .font(KleothFont.small)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    extra
                }
                .frame(width: 300 - 2 * KleothMetrics.spacingM, alignment: .leading)
                .padding(KleothMetrics.spacingM)
            }
    }
}

/// A text field that saves on Return and when it loses the focus. A field
/// that goes away with its page loses no focus in SwiftUI: `SettingsView`
/// saves every field before the page changes and when the window closes.
struct SettingsField: View {
    private let title: String
    private let line: String?
    @Binding private var text: String
    private let prompt: String?
    private let isSecret: Bool
    private let commit: () -> Void
    @FocusState private var isFocused: Bool

    init(
        _ title: String, line: String? = nil, text: Binding<String>, prompt: String? = nil, isSecret: Bool = false,
        commit: @escaping () -> Void
    ) {
        self.title = title
        self.line = line
        _text = text
        self.prompt = prompt
        self.isSecret = isSecret
        self.commit = commit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if isSecret {
                    SecureField(title, text: $text, prompt: prompt.map { Text($0) })
                } else {
                    TextField(title, text: $text, prompt: prompt.map { Text($0) })
                }
            }
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            // Not in the field's label, which gets only half the row.
            if let line {
                Text(line)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What a switch that is on still lacks ("Needs a folder"): it counts as off
/// until then. With a button that leads to the missing part.
struct SettingsHint: View {
    private let hint: String
    private let button: (String, () -> Void)?

    init(_ hint: String, button: (String, () -> Void)? = nil) {
        self.hint = hint
        self.button = button
    }

    var body: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            Label("\(hint) — off until then", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
                .font(.callout)
            if let (title, action) = button {
                Spacer(minLength: KleothMetrics.spacingS)
                Button(title, action: action)
            }
        }
    }
}

/// macOS's Accessibility access for Kleoth: given, or its two buttons.
///
/// Reaches the controller through `@EnvironmentObject` only, never
/// `DictationController.shared`: a plain static doesn't subscribe the view, so
/// the live state would never show.
struct SettingsAccessibilityRow: View {
    @EnvironmentObject private var dictation: DictationController

    var body: some View {
        // One view around both states: it keeps the look below alive when
        // they swap.
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            if dictation.isTrusted {
                KleothStatusLabel("Accessibility access granted", systemImage: "checkmark.circle.fill", tone: .success)
                    .font(.callout)
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: KleothMetrics.spacingS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility access")
                            .font(.callout)
                        Text(SettingsText.accessibility)
                            .font(KleothFont.small)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button("Grant…") { dictation.requestAccessibility() }
                    Button("Open System Settings") { AccessibilityPermission.openSystemSettings() }
                }
                Text(SettingsText.shortcutSilent)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
            }
        }
        // Access can be given or taken back in System Settings while this
        // window is open, and macOS says nothing about it.
        .task {
            while !Task.isCancelled {
                dictation.refreshTrust()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// Calendar access in its three states (personal-context design §1): given,
/// never asked (Enable: the one request, as the popover's suggestion and
/// onboarding make it), or refused (only System Settings can change it then).
struct SettingsCalendarRow: View {
    @EnvironmentObject private var controller: RecordingController

    var body: some View {
        Group {
            if controller.calendarAuthorized {
                Label("Meetings are named from your calendar event.", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
                    .tint(KleothPalette.successTint)
            } else if controller.calendarAccessRefused {
                HStack {
                    Text("Calendar access is off for Kleoth")
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button("Open System Settings") {
                        if let url = URL(string: OnboardingView.calendarSettingsURL) { NSWorkspace.shared.open(url) }
                    }
                }
            } else {
                HStack {
                    Text("Name meetings from your calendar")
                    Spacer(minLength: KleothMetrics.spacingM)
                    Button("Enable") {
                        UserDefaults.standard.set(true, forKey: MenuView.calendarSuggestionKey)
                        Task { await controller.requestCalendarAccess() }
                    }
                    .disabled(DemoMode.isOn)
                }
            }
        }
        .onAppear { controller.refreshCalendarStatus() }
    }
}

/// The quiet caption under a section, one text under the other.
struct SettingsFooter: View {
    private let texts: [String]

    init(_ texts: String...) { self.texts = texts }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            ForEach(texts, id: \.self) { Text($0) }
        }
        .font(KleothFont.small)
        .foregroundStyle(.secondary)
        .padding(.top, KleothMetrics.spacingXS)
    }
}

/// A section header's small refresh button.
struct SettingsRefreshButton: View {
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .imageScale(.small)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(label)
    }
}
