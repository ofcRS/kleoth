import AppKit
import KleothCore
import SwiftUI

/// Puts text on the clipboard and shows "Copied" for 1.5 s in the toolbar, whichever way it was copied.
@MainActor final class MeetingPageClipboard: ObservableObject {
    @Published private(set) var isCopied = false
    private var reset: Task<Void, Never>?

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        VoiceOver.say("Copied")
        isCopied = true
        reset?.cancel()
        reset = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            self?.isCopied = false
        }
    }
}

/// Copy: the texts of the meeting, its link and the paths of its files. One that isn't there is off.
struct MeetingCopyMenu: View {
    let meeting: RecentMeeting
    @ObservedObject var clipboard: MeetingPageClipboard
    /// As Markdown.
    let summary: String?
    let tasks: () -> String?
    let transcript: Transcript?

    var body: some View {
        Menu {
            Button("Summary") { summary.map(clipboard.copy) }
                .keyboardShortcut(Self.shortcut)
                .disabled(summary == nil)
            Button("Tasks") { tasks().map(clipboard.copy) }
                .disabled(tasks() == nil)
            Button("Transcript") { transcript.map { clipboard.copy(MeetingCopyText.transcript($0)) } }
                .disabled(transcript == nil)
            Divider()
            Button("Link") { clipboard.copy(AfterMeetingLink.url(forMeetingId: meeting.id)) }
                .disabled(!exists(meeting.directory))
            path("Transcript Path", "transcript.md")
            path("Summary Path", "summary.md")
        } label: {
            Label(clipboard.isCopied ? "Copied" : "Copy", systemImage: clipboard.isCopied ? "checkmark" : "doc.on.doc")
                .labelStyle(.titleAndIcon)
        }
    }

    static let shortcut = KeyboardShortcut("c", modifiers: [.command, .shift])

    private func path(_ title: String, _ name: String) -> some View {
        let file = meeting.directory.appendingPathComponent(name)
        return Button(title) { clipboard.copy(file.path) }
            .disabled(!exists(file))
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

/// "…": what can be done with the meeting, and under what sends something, what goes to whom.
struct MeetingMoreMenu: View {
    @EnvironmentObject private var controller: RecordingController

    let meeting: RecentMeeting
    let commands: MeetingPageCommands
    let runs: [AfterSummaryStep]
    let hasSummary: Bool
    let scrollToRating: () -> Void
    let renameSpeakers: () -> Void

    var body: some View {
        // As drawn: a click sends to nobody the lines don't name.
        let receiver = SummaryReceiver(controller.aiInUse(.summary), localServer: controller.settings.effectiveProviderSettings.localServerURL)
        Menu {
            item(.renameSpeakers, action: renameSpeakers)
            item(.writeSummary) { send { await controller.summarize(meeting, receiver: receiver) } }
            item(.transcribeOnDevice) {
                send {
                    if meeting.isProcessed {
                        await controller.transcribeOnDevice(meeting, receiver: receiver)
                    } else {
                        await controller.transcribeSaved(meeting, receiver: receiver)
                    }
                }
            }
            .help(meeting.isProcessed ? "The current transcript is kept as a version." : "")
            item(.transcribeInCloud) { send { await controller.fullyTranscribe(meeting, receiver: receiver) } }
            if has(.writeSummary) || has(.transcribeOnDevice) || has(.transcribeInCloud) {
                NewSummaryLines(cloud: has(.transcribeInCloud) ? .offered(hasKey: controller.hasElevenLabsKey) : nil, runs: runs, isMenu: true)
            }
            Divider()
            MeetingCoverMenu(meeting: meeting, hasSummary: hasSummary, scrollToRating: scrollToRating)
            item(.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([meeting.directory]) }
            Divider()
            item(.removeTranscription) { MeetingDialogs.shared.removal = [meeting] }
            item(.moveToTrash) { controller.deleteMeeting(meeting) }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .help("More")
    }

    private func has(_ command: MeetingPageCommand) -> Bool { commands.items.contains { $0.command == command } }

    @ViewBuilder
    private func item(_ command: MeetingPageCommand, action: @escaping () -> Void) -> some View {
        if let item = commands.items.first(where: { $0.command == command }) {
            Button(item.title, action: action)
                .disabled(!item.isEnabled)
        }
    }

    private func send(_ work: @escaping @MainActor () async -> Void) {
        guard !DemoMode.isOn else { return }
        Task { await work() }
    }
}
