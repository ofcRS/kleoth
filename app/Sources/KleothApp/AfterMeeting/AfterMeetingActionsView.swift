import AppKit
import KleothCore
import SwiftUI

/// The meeting page's "After this meeting" (design 2026-12-06 §9): one row
/// per action that is on or ever ran here — its state, its last error,
/// Run / Run again, and Dismiss on a failure (it leaves History's mark). Folded to one line when everything is done; open when
/// anything failed, waits or runs. Hidden when no action is on and none ever
/// ran here. Reads the controller's copy of `actions.json`: no file is read in
/// a view.
struct AfterMeetingActionsView: View {
    @EnvironmentObject private var after: AfterMeetingController

    let directory: URL
    /// The summary is from an earlier transcript: nothing runs until there is a new one.
    var waitsForSummary = false

    @State private var expanded: Bool?
    @State private var copiedAnswer = false

    private var record: AfterMeetingRecord { after.record(for: directory) ?? AfterMeetingRecord() }

    /// The actions with something to show: one that ran here, or one that is
    /// READY. An action on without its value is off here too (design
    /// 2026-12-08 §2): no row, no message; Settings says what it needs.
    private var actions: [AfterMeetingAction] {
        AfterMeetingAction.runOrder.filter { entry($0) != nil || after.readiness($0).isReady }
    }

    /// The action's entry, or the one a newer Kleoth wrote that this one
    /// can't read (shown as failed, kept as it is on disk). An old "not set"
    /// failure is shown as never run (`AfterMeetingRecord.shown`).
    private func entry(_ action: AfterMeetingAction) -> AfterMeetingEntry? {
        record.shown(action)
    }

    /// Open by default when something needs a look: a failure, a wait, a run.
    private var needsAttention: Bool {
        actions.contains { action in
            after.isRunning(action, at: directory)
                || (record[action] != nil && entry(action).map { $0.state != .done && $0.dismissedAt == nil } ?? false)
        }
    }

    var body: some View {
        if !actions.isEmpty {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded ?? needsAttention },
                set: { expanded = $0 }
            )) {
                VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
                    ForEach(actions) { action in
                        row(action)
                        if action == .prompt, entry(.prompt) != nil, let answer = after.promptAnswer(at: directory) {
                            promptAnswer(answer)
                        }
                    }
                }
                .padding(.top, KleothMetrics.spacingS)
                .onAppear {
                    if record[.prompt] != nil { after.loadPromptAnswer(at: directory) }
                }
            } label: {
                HStack(spacing: KleothMetrics.spacingS) {
                    Text("After this meeting")
                        .font(.callout.weight(.semibold))
                    Text(summaryLine)
                        .font(.callout)
                        .foregroundStyle(record.failedActions.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(KleothPalette.failureText))
                        .lineLimit(1)
                }
            }
            .kleothCard(padding: KleothMetrics.spacingM)
        }
    }

    private var summaryLine: String {
        let failed = record.failedActions
        if !failed.isEmpty { return "\(failed.map(\.title).joined(separator: ", ")) failed" }
        if actions.contains(where: { after.isRunning($0, at: directory) }) { return "Running…" }
        let states = actions.map { entry($0)?.state }
        if states.contains(where: { $0 == .pending }) { return "Waiting" }
        if states.allSatisfy({ $0 == .done }) { return "All done" }
        return "\(states.filter { $0 == .done }.count) of \(actions.count) done"
    }

    private func row(_ action: AfterMeetingAction) -> some View {
        let entry = entry(action)
        let readable = record[action] != nil && entry != nil
        let running = after.isRunning(action, at: directory)
        let enabled = after.readiness(action).isReady
        return HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            icon(entry: entry, running: running)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.callout.weight(.medium))
                Text(status(entry: entry, running: running, enabled: enabled))
                    .font(.caption)
                    .foregroundStyle(entry?.state == .failed ? AnyShapeStyle(KleothPalette.failureText) : AnyShapeStyle(.secondary))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if readable, let entry, entry.state == .failed, entry.dismissedAt == nil, !running {
                Button("Dismiss") {
                    after.dismiss(action, in: directory)
                }
                .controlSize(.small)
                .help("Keep this failure here but take it off History. Nothing runs again by itself.")
            }
            Button(entry == nil ? "Run" : "Run Again") {
                after.runAgain(action, in: directory)
            }
            .controlSize(.small)
            .disabled(running || !enabled || after.isQueued(directory))
            .help(enabled ? runHelp(action) : offHelp(action))
        }
    }

    private func status(entry: AfterMeetingEntry?, running: Bool, enabled: Bool) -> String {
        if running { return "Running…" }
        guard let entry else { return "Not run" }
        if entry.state == .pending, !enabled { return "Off in Settings — waits until it is on again" }
        if entry.state == .pending, waitsForSummary { return "Waits for a new summary" }
        if entry.state == .failed, entry.dismissedAt != nil { return "\(AfterMeetingScan.describe(entry)) · Dismissed" }
        return AfterMeetingScan.describe(entry)
    }

    private func offHelp(_ action: AfterMeetingAction) -> String {
        if let hint = after.readiness(action).hint { return "\(hint): set it in Settings → After a Meeting." }
        return "Turn it on in Settings → After a Meeting."
    }

    private func runHelp(_ action: AfterMeetingAction) -> String {
        switch action {
        case .notes: "Write this meeting's note again (a note you edited is kept)."
        case .reminders: "Add the tasks not in Reminders yet."
        case .webhook: "Send this meeting to the webhook again."
        case .agent: "Send this meeting to your agent again (it gets it a second time)."
        case .prompt: "Run your prompt on this meeting again (the answer here is replaced)."
        case .command: "Run the command on this meeting again."
        }
    }

    /// Your prompt's answer (design 2026-12-08 §4): the text as the provider
    /// wrote it, selectable, with Copy. Read by the controller, never here.
    private func promptAnswer(_ answer: String) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            ScrollView {
                Text(answer)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            HStack {
                Spacer()
                Button(copiedAnswer ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                    copiedAnswer = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        copiedAnswer = false
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(KleothMetrics.spacingS)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .padding(.leading, 16 + KleothMetrics.spacingS)
    }

    @ViewBuilder
    private func icon(entry: AfterMeetingEntry?, running: Bool) -> some View {
        if running {
            ProgressView().controlSize(.mini)
        } else {
            switch entry?.state {
            case .done?:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(KleothPalette.successTint)
            case .failed?:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(KleothPalette.failureTint)
            case .pending?:
                Image(systemName: "clock").foregroundStyle(KleothPalette.pendingTint)
            case nil:
                Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            }
        }
    }
}
