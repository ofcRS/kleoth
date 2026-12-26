import AppKit
import SwiftUI

/// The field of the find panel and of a page's bar. AppKit's own: SwiftUI's focus doesn't reach a field in the toolbar, and only
/// here can text that an input method still composes be told from text that is typed.
struct FindField: NSViewRepresentable {
    enum Key { case up, down, enter, shiftEnter, escape }

    let prompt: String
    let size: CGFloat
    let text: String
    /// Another number: the field takes the keys and selects its text. 0: it leaves them where they are.
    let focus: Int
    let type: @MainActor (String) -> Void
    let press: @MainActor (Key) -> Void
    /// Another view of the window has them.
    var lostKeys: @MainActor () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: text)
        field.wantsKeys = focus != 0
        field.font = .systemFont(ofSize: size)
        field.placeholderString = prompt
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        context.coordinator.focus = focus
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.field = self
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
        if context.coordinator.focus != focus {
            context.coordinator.focus = focus
            if focus != 0 { field.takeKeys() }
        }
    }

    final class Field: NSTextField {
        fileprivate var wantsKeys = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard wantsKeys, window != nil else { return }
            wantsKeys = false
            takeKeys()
        }

        /// Selects its text too.
        func takeKeys() { window?.makeFirstResponder(self) }

        /// The click that brings Kleoth to the front goes into the field too.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: FindField?
        var focus = 0

        func controlTextDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextField, (view.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            field?.type(view.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            // The keys are the input method's. Escape takes away what it composes.
            if textView.hasMarkedText() {
                guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
                textView.insertText("", replacementRange: textView.markedRange())
                return true
            }
            switch command {
            case #selector(NSResponder.moveUp(_:)): field?.press(.up)
            case #selector(NSResponder.moveDown(_:)): field?.press(.down)
            case #selector(NSResponder.insertNewline(_:)):
                field?.press(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .shiftEnter : .enter)
            // Never passed on: the window would leave full screen, or close.
            case #selector(NSResponder.cancelOperation(_:)): field?.press(.escape)
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            // Not before the other view has them.
            guard let view = notification.object as? NSTextField else { return }
            DispatchQueue.main.async { [weak self, weak view] in
                guard let view, let window = view.window, view.currentEditor() == nil, window.firstResponder !== view else { return }
                self?.field?.lostKeys()
            }
        }
    }
}
