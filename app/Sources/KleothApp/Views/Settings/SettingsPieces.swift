import AppKit
import KleothCore
import SwiftUI

/// What the Settings pages are built from: titles and rows. Three sizes: 15 semibold for a section, 13 for a row, 12 for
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
