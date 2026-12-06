import SwiftUI
import AppKit
import KleothCore

/// Settings → Meetings → Personal context (design 2026-12-06): the opt-in
/// switch, whose caption says what goes where; the profile (`me.md`: Edit,
/// its size); the people files (how many, Rebuild); the folder; and a preview
/// of exactly what the next summary would carry. No illustration.
struct SettingsPersonalContextSection: View {
    @EnvironmentObject private var controller: RecordingController

    /// The provider summaries resolve to now (nil until the first status lands).
    let provider: AIProvider?

    @State private var enabled = false
    @State private var profileCharacters: Int?
    @State private var peopleFiles = 0
    @State private var isRebuilding = false
    @State private var preview: PreviewContent?

    var body: some View {
        Section {
            Toggle("Use personal context in summaries", isOn: Binding(
                get: { enabled },
                set: { on in
                    enabled = on
                    controller.updatePersonalContext(on)
                    refresh()
                }
            ))
            .disabled(DemoMode.isOn)

            if enabled {
                LabeledContent("Profile") {
                    HStack(spacing: KleothMetrics.spacingM) {
                        Text(profileLabel)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button("Edit Profile") { editProfile() }
                    }
                }
                LabeledContent("People") {
                    HStack(spacing: KleothMetrics.spacingM) {
                        Text(peopleFiles == 1 ? "1 file" : "\(peopleFiles) files")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button(isRebuilding ? "Rebuilding…" : "Rebuild") { rebuildPeople() }
                            .disabled(isRebuilding)
                            .help("Write a file for everyone in your meetings' calendar events. Your notes in those files are kept.")
                    }
                }
                LabeledContent("Folder") {
                    HStack(spacing: KleothMetrics.spacingM) {
                        Button("Show in Finder") { showFolder() }
                        Button("Preview…") { showPreview() }
                            .help("Exactly what the next summary of your newest meeting would carry")
                    }
                }
            }
        } header: {
            Text("Personal context")
        } footer: {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, KleothMetrics.spacingXS)
        }
        .onAppear {
            enabled = controller.settings.personalContext
            refresh()
        }
        .sheet(item: $preview) { content in
            PersonalContextPreviewSheet(content: content)
        }
    }

    // MARK: - Words

    private var caption: String {
        let destination: String
        switch provider {
        case .localServer?: destination = "your local server"
        case let provider?: destination = "\(provider.displayName), a cloud service"
        case nil: destination = "your summary provider"
        }
        return "Off by default. On: each summary request also carries your profile (me.md), what Kleoth knows about the meeting's people and your notes in their files, the calendar event's notes, and the TL;DR and action items of up to three earlier meetings that everyone in this one was in — at most 6,000 characters, quoted as data. It goes only to the summary provider, now \(destination). Before it goes, Kleoth removes e-mail addresses, link passwords and passcode or PIN lines from it; anything else you or an invite wrote goes as written. Everything is a plain file in \(contextFolderLabel), and each meeting's context.json shows what its summary was sent."
    }

    private var contextFolderLabel: String {
        (files.directory.path as NSString).abbreviatingWithTildeInPath
    }

    private var profileLabel: String {
        guard let profileCharacters else { return "Empty: nothing sent" }
        let shown = profileCharacters.formatted()
        return profileCharacters > PersonalContextPrompt.profileLimit
            ? "\(shown) characters (the first \(PersonalContextPrompt.profileLimit.formatted()) are sent)"
            : "\(shown) characters"
    }

    // MARK: - Files

    private var files: PersonalContextFiles { PersonalContextFiles(outputDir: controller.settings.outputDir) }

    private func refresh() {
        let files = files
        profileCharacters = files.readProfile()?.count
        peopleFiles = (try? FileManager.default.contentsOfDirectory(atPath: files.peopleDirectory.path))?
            .filter { $0.hasSuffix(".md") }.count ?? 0
    }

    private func editProfile() {
        let files = files
        _ = try? files.createProfileIfMissing()
        // A Markdown file may have no default app: TextEdit then.
        if !NSWorkspace.shared.open(files.profileURL),
           let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open([files.profileURL], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func showFolder() {
        let files = files
        try? FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        let target = FileManager.default.fileExists(atPath: files.profileURL.path) ? files.profileURL : files.directory
        NSWorkspace.shared.activateFileViewerSelecting([target.standardizedFileURL])
    }

    private func rebuildPeople() {
        isRebuilding = true
        let outputDir = controller.settings.outputDir
        Task {
            _ = await Task.detached(priority: .userInitiated) {
                let context = PersonalContext(outputDir: outputDir)
                return context.people.rebuildAll(scan: ContextMeetingScan.scan(outputDir: outputDir)).count
            }.value
            isRebuilding = false
            refresh()
        }
    }

    private func showPreview() {
        let outputDir = controller.settings.outputDir
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                PersonalContext(outputDir: outputDir).preview()
            }.value
            preview = PreviewContent(meetingTitle: result.meetingTitle, block: result.block)
        }
    }
}

/// What the preview sheet shows.
struct PreviewContent: Identifiable {
    let id = UUID()
    let meetingTitle: String?
    let block: PersonalContextBlock?
}

/// The block as the next summary would carry it, with its sources.
private struct PersonalContextPreviewSheet: View {
    let content: PreviewContent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Text("Personal context preview")
                .font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(content.block?.text ?? "Nothing to send: no profile text, no event notes, and no people or earlier meetings Kleoth knows for this meeting. The summary request stays exactly as without personal context.")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(KleothMetrics.spacingS)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if let block = content.block {
                Text(sourcesLine(block))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(KleothMetrics.spacingL)
        .frame(width: 560, height: 520)
    }

    private var subtitle: String {
        let meeting = content.meetingTitle.map { "for “\($0)”, your newest transcribed meeting" } ?? "with no transcribed meeting yet (the profile alone)"
        return "What a summary would carry \(meeting). The quote code is a sample: each request draws its own. Nothing was sent or written."
    }

    private func sourcesLine(_ block: PersonalContextBlock) -> String {
        let sent = block.sources.filter { $0.status != "left_out" }.count
        let cut = block.sources.filter { $0.status == "cut" }.count
        let left = block.sources.filter { $0.status == "left_out" }.count
        var parts = ["\(block.text.count.formatted()) of \(PersonalContextPrompt.totalLimit.formatted()) characters", "\(sent) source\(sent == 1 ? "" : "s") sent"]
        if cut > 0 { parts.append("\(cut) shortened") }
        if left > 0 { parts.append("\(left) left out over the caps") }
        return parts.joined(separator: " · ")
    }
}
