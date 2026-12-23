import KleothCore
import SwiftUI

/// The user's agent: where it runs, and what belongs to the place the sheet was
/// opened from. Check that and the "Your agent" automation share the connection.
struct AgentSheet: View {
    let place: AgentDraft.Place
    let turningOn: Bool
    @EnvironmentObject private var live: LiveCheckController
    @EnvironmentObject private var after: AfterMeetingController

    init(_ place: AgentDraft.Place, turningOn: Bool) {
        self.place = place
        self.turningOn = turningOn
    }

    var body: some View {
        // Turning Check that on turns the transcription during the call on too.
        AgentForm(state: SettingsSheetState(AgentDraft(place, liveCheck: live.settings, afterMeeting: after.settings), turningOn: turningOn),
                  background: live.settings.backgroundTranscription || turningOn) { changes in
            switch place {
            case .checkThat: live.save(changes, turningOn: turningOn)
            case .automation: after.save(changes, turningOn: turningOn ? .agent : nil)
            }
        }
    }
}

struct AgentForm: View {
    let state: SettingsSheetState<AgentDraft>
    /// The whole call is transcribed: the first time under More means something else then.
    let background: Bool
    @State var showsMore = false
    let save: ([SettingsChange]) -> Void

    var body: some View {
        SettingsDraftSheet("Your agent", state: state, lines: lines, save: save) { draft, loaded in
            Form {
                TextField("SSH host", text: draft.host, prompt: Text("devbox or user@host"))
                TextField("T3 project", text: draft.project, prompt: Text(place == .checkThat ? "project id" : "for a new thread per meeting"))
                TextField("T3 provider", text: draft.provider, prompt: Text("optional"))
                TextField("T3 model", text: draft.model, prompt: Text("optional, with the provider"))
                TextField("Extra ssh options", text: draft.sshOptions, prompt: Text("optional, e.g. -i ~/.ssh/id_ed25519"))
                switch place {
                case .checkThat:
                    TextField("Context file", text: draft.contextFile, prompt: Text("optional Markdown file"))
                case .automation:
                    TextField("T3 thread", text: draft.thread, prompt: Text("empty: a new thread per meeting"))
                    LabeledContent("Instructions") {
                        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
                            SettingsTextArea(title: "Instructions", text: draft.instructions, minHeight: 80)
                            if draft.wrappedValue.instructions.isEmpty {
                                Text("Empty: “\(AfterMeetingAgent.defaultInstructions)”")
                                    .font(KleothFont.small)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .settingsSheetForm()
            // Not among the fields: its longer labels would push them aside.
            if place == .checkThat {
                DisclosureGroup("More", isExpanded: $showsMore) {
                    times(draft, loaded: loaded)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, KleothMetrics.spacingS)
                }
            }
        }
    }

    private var place: AgentDraft.Place { state.loaded.place }

    /// What is sent once it is on comes first when the sheet turns it on.
    private func lines(_ draft: AgentDraft) -> [String] {
        switch place {
        case .checkThat:
            let hasFile = !draft.contextFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let turnsOn = [SettingsText.checkThat(on: false, background: false, contextFile: hasFile), SettingsText.checkThatTurnOn]
            return (state.turningOn ? turnsOn : []) + [SettingsText.agentMachine]
        case .automation:
            return (state.turningOn ? [SettingsText.agent] : []) + [SettingsText.agentMachineShared]
        }
    }

    private func times(_ draft: Binding<AgentDraft>, loaded: AgentDraft) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            SettingsSecondsPicker(title: background ? "Audio kept for a press to catch up" : "A press transcribes the last",
                                  offered: [60, 120, 180, 300, 600, 900], stored: loaded.windowSeconds, seconds: draft.windowSeconds)
            if background {
                Text(SettingsText.keptSound)
                    .font(KleothFont.small)
                    .foregroundStyle(.secondary)
            }
            SettingsSecondsPicker(title: "Keep an answer up", offered: LiveCheckSettings.cardChoices,
                                  stored: loaded.cardSeconds, zero: "Until closed", seconds: draft.cardSeconds)
                .padding(.top, KleothMetrics.spacingXS)
        }
    }
}
