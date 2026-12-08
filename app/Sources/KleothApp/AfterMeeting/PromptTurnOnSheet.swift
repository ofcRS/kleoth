import KleothCore
import SwiftUI

/// Asks for the prompt when "Run my prompt on every meeting" is turned on
/// without one (design 2026-12-08 §2, §4): a preset to start from, a name, the
/// text. Turn On writes them and the switch; Cancel leaves it off.
struct PromptTurnOnSheet: View {
    let turnOn: (_ name: String, _ text: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Text("Your prompt")
                .font(.headline)
            Text("Kleoth runs it on every meeting once its summary is written, and keeps the answer with the meeting. Start from one of these, or write your own.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: KleothMetrics.spacingS) {
                ForEach(AfterMeetingPromptPreset.allCases) { preset in
                    Button(preset.title) {
                        name = preset.title
                        text = preset.text
                    }
                    .controlSize(.small)
                }
            }
            TextField("Name", text: $name, prompt: Text(AfterMeetingPromptPreset.defaultName))
            TextEditor(text: $text)
                .font(.callout)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Turn On") {
                    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    turnOn(name.isEmpty ? AfterMeetingPromptPreset.defaultName : name, trimmed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(KleothMetrics.spacingL)
        .frame(width: 620)
    }
}
