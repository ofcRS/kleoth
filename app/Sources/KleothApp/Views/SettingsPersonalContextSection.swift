import SwiftUI
import AppKit
import KleothCore

/// Settings → Summaries → What it knows, personal context (design 2026-12-06):
/// the opt-in switch, whose line says what goes to whom; the profile (`me.md`: Edit,
/// its size); the people files (how many, Rebuild); the folder; and a preview
/// of exactly what the next summary would carry. No illustration.
struct SettingsPersonalContextRows: View {
    @EnvironmentObject private var controller: RecordingController

    @State private var enabled = false
    @State private var profileCharacters: Int?
    @State private var peopleFiles = 0
    @State private var isRebuilding = false

    var body: some View {
        SettingsToggle(
            "Use personal context in summaries",
            line: SettingsText.personalContext(summaryAI: controller.aiInUse(.summary)),
            isOn: Binding(
                get: { enabled },
                set: { on in
                    enabled = on
                    controller.updatePersonalContext(on)
                    refresh()
                }
            ),
            help: SettingsHelpPopover(
                about: "Use personal context in summaries", text: SettingsHelp.personalContext(folder: contextFolderLabel)))
            .disabled(DemoMode.isOn)
            // On the row that is always there: a modifier on them all would
            // apply to each.
            .onAppear {
                enabled = controller.settings.personalContext
                refresh()
            }

        if enabled {
            LabeledContent("Profile") {
                HStack(spacing: KleothMetrics.spacingM) {
                    Text(profileLabel)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button("Edit Profile") { editProfile() }
                }
            }
            LabeledContent {
                HStack(spacing: KleothMetrics.spacingM) {
                    Text(peopleFiles == 1 ? "1 file" : "\(peopleFiles) files")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button(isRebuilding ? "Rebuilding…" : "Rebuild") { rebuildPeople() }
                        .disabled(isRebuilding)
                }
            } label: {
                SettingsRowLabel("People", SettingsText.peopleFiles)
            }
            LabeledContent("Folder") {
                HStack(spacing: KleothMetrics.spacingM) {
                    Button("Show in Finder") { showFolder() }
                    Button("Preview…") { showPreview() }
                        .help("Exactly what the next summary of your newest meeting would carry")
                }
            }
        }
    }

    // MARK: - Words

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
            SettingsRouting.shared.open(PersonalContextPreviewSheet(block: result.block))
        }
    }
}

/// The block as the next summary would carry it, with its sources.
private struct PersonalContextPreviewSheet: View {
    let block: PersonalContextBlock?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Text("Personal context preview")
                .font(KleothFont.section)
            if block != nil {
                Text(SettingsText.previewSample)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                Text(block?.text ?? SettingsText.previewEmpty)
                    .font(KleothFont.small.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(KleothMetrics.spacingS)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if let block {
                Text(sourcesLine(block))
                    .font(KleothFont.small)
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

    private func sourcesLine(_ block: PersonalContextBlock) -> String {
        let used = block.sources.filter { $0.status != "left_out" }.count
        let cut = block.sources.filter { $0.status == "cut" }.count
        let left = block.sources.filter { $0.status == "left_out" }.count
        var parts = ["\(block.text.count.formatted()) of \(PersonalContextPrompt.totalLimit.formatted()) characters", "\(used) source\(used == 1 ? "" : "s")"]
        if cut > 0 { parts.append("\(cut) shortened") }
        if left > 0 { parts.append("\(left) left out over the caps") }
        return parts.joined(separator: " · ")
    }
}
