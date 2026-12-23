import AppKit
import KleothCore
import SwiftUI

/// Names and spellings, one per line. Saved while typing, so there is no Cancel.
struct SpellingsSheet: View {
    @Binding var text: String
    /// The AIs that get the list besides ElevenLabs.
    let readers: [AIInUse]
    @EnvironmentObject private var dictation: DictationController
    @Environment(\.dismiss) private var dismiss
    @State private var saving: Task<Void, Never>?

    init(text: Binding<String>, readers: [AIInUse]) {
        _text = text
        self.readers = readers
    }

    var body: some View {
        SettingsSheetBody("Names and spellings", lines: [SettingsText.namesAndSpellings(readers)]) {
            SettingsTextArea(title: "Names and spellings", text: typed, minHeight: 280, isMonospaced: true)
        } footer: {
            Text(count == 1 ? "1 term" : "\(count) terms").foregroundStyle(.secondary)
        } buttons: {
            // Return is a new line in the list, so Esc closes it.
            Button("Done") {
                saveNow()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in saveNow() }
    }

    private var count: Int { PersonalDictionaryStore.parse(text: text).count }

    /// Only typing saves. A text that Settings loads doesn't: an unreadable
    /// list reads as empty, and would be written over.
    private var typed: Binding<String> {
        Binding(get: { text }, set: { new in
            guard new != text else { return }
            text = new
            saving?.cancel()
            // Not tied to the view: closing the sheet right after typing still saves.
            saving = Task {
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled else { return }
                save(new)
            }
        })
    }

    /// What was typed less than half a second ago.
    private func saveNow() {
        guard saving != nil else { return }
        save(text)
    }

    private func save(_ list: String) {
        saving?.cancel()
        saving = nil
        dictation.saveDictionaryTerms(PersonalDictionaryStore.parse(text: list))
    }
}
