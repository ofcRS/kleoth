import KleothCore
import SwiftUI

/// What the window asks over itself. The window shows it, never the page: macOS 26 crashes when the view that opened a
/// sheet goes away while the sheet is still coming down, and choosing another meeting does that.
@MainActor final class WindowQuestions: ObservableObject {
    static let shared = WindowQuestions()

    struct SpeakerNames: Identifiable {
        let id = UUID()
        let directory: URL
        let transcript: Transcript
        let speakerId: String?
    }

    /// As they were at the click: those the question named are the ones it is about.
    struct Transcription {
        var meetings: [RecentMeeting]
        var receiver: SummaryReceiver
        var message: String
    }

    @Published var speakerNames: SpeakerNames?
    /// The meetings Remove Transcription asks about.
    @Published var removal: [RecentMeeting]?
    @Published var transcription: Transcription?
    /// Covers OpenRouter bills for.
    @Published var covers: [RecentMeeting]?
    @Published var dictations: Set<DictationLogEntry.ID>?
    @Published var problem: String?

    /// The `window` script puts its own here.
    var loadStatus: (RecordingController) async -> Void = { await $0.refreshProviderStatus() }

    /// The question about transcribing on its way.
    private var asking: Task<Void, Never>?
    /// What it will be about: the newest click.
    private var toTranscribe: [RecentMeeting] = []

    private init() {}

    func renameSpeakers(of transcript: Transcript, in directory: URL, startingWith speakerId: String?) {
        guard speakerNames == nil else { return }
        speakerNames = SpeakerNames(directory: directory, transcript: transcript, speakerId: speakerId)
    }

    /// Asks first, then one after another, and leaves alone what has a transcript by then.
    func transcribe(_ meetings: [RecentMeeting], controller: RecordingController) {
        let meetings = meetings.filter { !$0.isProcessed && !controller.isProcessingMeeting($0.directory) }
        guard !meetings.isEmpty, transcription == nil else { return }
        toTranscribe = meetings
        guard asking == nil else { return }
        asking = Task {
            // The question names the AI.
            if controller.providerStatus == nil { await loadStatus(controller) }
            guard !Task.isCancelled else { return }
            asking = nil
            let meetings = toTranscribe
            let providers = controller.settings.effectiveProviderSettings, ai = controller.aiInUse(.summary)
            let obstacle = MeetingRetry.summarize.obstacle(
                summary: controller.providerStatus?.summary, pick: providers.pick, hasCloudKey: controller.hasElevenLabsKey)
            let runs = obstacle != nil || ai == .notSetUp ? []
                : WindowText.runs(meetings.map { AfterMeetingController.shared?.afterSummary(in: $0.directory) ?? [] })
            let lines = MeetingText.newSummary(
                ai: ai, localServer: providers.localServerURL, personalContext: controller.settings.personalContext,
                spellings: !AppConfig.dictionaryStore.sentTerms().isEmpty, obstacle: obstacle, cloud: nil, runs: runs)
            transcription = Transcription(
                meetings: meetings, receiver: SummaryReceiver(ai, localServer: providers.localServerURL),
                message: WindowText.transcribeMessage(lines, count: meetings.count, runs: runs))
        }
    }

    /// OpenRouter bills each cover, so five or more ask first.
    func draw(_ meetings: [RecentMeeting], with controller: CoverController) {
        if controller.engine == .openRouter, meetings.count >= 5 { covers = meetings } else { controller.draw(meetings) }
    }

    func windowClosed() {
        asking?.cancel()
        asking = nil
        speakerNames = nil
        removal = nil
        transcription = nil
        covers = nil
        dictations = nil
        problem = nil
    }
}

/// The questions, each on a view of its own: of two on one view, one never opens.
struct WindowQuestionsView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    @EnvironmentObject private var dictation: DictationController
    @ObservedObject private var questions = WindowQuestions.shared
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        ZStack {
            Color.clear.sheet(item: $questions.speakerNames) { names in
                SpeakerRenameView(meetingDir: names.directory, transcript: names.transcript, speakerId: names.speakerId)
                    .environmentObject(controller)
            }
            question($questions.removal, { SettingsText.removeTranscripts($0.count) }, message: { _ in SettingsText.removeGoesToTrash }) { meetings in
                Button("Remove", role: .destructive) { controller.removeTranscriptions(meetings) }
            }
            question($questions.transcription, { WindowText.transcribeQuestion($0.meetings.count) }, message: \.message) { asked in
                Button("Transcribe") { controller.transcribeOnDevice(asked.meetings, receiver: asked.receiver) }
            }
            question($questions.covers, { "Draw \($0.count) covers with OpenRouter?" },
                     message: { _ in "Each one is billed to your OpenRouter account." }) { meetings in
                Button("Draw Covers") { covers.draw(meetings) }
            }
            question($questions.dictations, { WindowText.deleteDictations($0.count) }, message: warning) { ids in
                Button("Delete", role: .destructive) { delete(ids) }
            }
            Color.clear.alert("Not deleted", isPresented: isPresented($questions.problem), presenting: questions.problem) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The buttons get what was asked about, not what is there when the dialog has cleared it.
    private func question<Asked, Buttons: View>(_ asked: Binding<Asked?>, _ title: (Asked) -> String, message: @escaping (Asked) -> String,
                                                @ViewBuilder buttons: @escaping (Asked) -> Buttons) -> some View {
        Color.clear.confirmationDialog(
            asked.wrappedValue.map(title) ?? "", isPresented: isPresented(asked), titleVisibility: .visible, presenting: asked.wrappedValue
        ) { asked in
            buttons(asked)
            Button("Cancel", role: .cancel) {}
        } message: { Text(message($0)) }
    }

    private func isPresented<Asked>(_ asked: Binding<Asked?>) -> Binding<Bool> {
        Binding(get: { asked.wrappedValue != nil }, set: { if !$0 { asked.wrappedValue = nil } })
    }

    private func warning(_ ids: Set<DictationLogEntry.ID>) -> String {
        (main.dictations ?? []).contains { ids.contains($0.id) && $0.isPending } ? WindowText.deleteWarningWithSound : WindowText.deleteWarning
    }

    private func delete(_ ids: Set<DictationLogEntry.ID>) {
        Task {
            // Day by day: some can be gone when one fails. The page reads them again either way.
            do { try await dictation.deleteDictations(ids: ids) } catch { questions.problem = error.localizedDescription }
        }
    }
}
