import KleothCore
import SwiftUI

/// The View menu, and Find in the Edit menu. They are there while a window makes Kleoth an app with a menu bar.
struct WindowCommands: Commands {
    @ObservedObject private var page = PageCommands.shared

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("Meetings") { MainWindow.shared.show(.meetings) }.keyboardShortcut("1")
            Button("Dictations") { MainWindow.shared.show(.dictations) }.keyboardShortcut("2")
            Button("Screen Recordings") { MainWindow.shared.show(.screenRecordings) }.keyboardShortcut("3")
            Divider()
        }
        SidebarCommands()
        CommandGroup(after: .textEditing) {
            Button("Find Everything…") { FindPanel.shared.toggle() }.keyboardShortcut("k")
            Button("Find in Meeting…") { page.begin() }.keyboardShortcut("f").disabled(!page.hasPage)
            Button("Find Next") { page.step(1) }.keyboardShortcut("g").disabled(!page.hasMatches)
            Button("Find Previous") { page.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!page.hasMatches)
        }
    }
}
