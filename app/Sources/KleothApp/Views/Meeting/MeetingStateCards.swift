import AppKit
import KleothCore
import SwiftUI

/// What there is to say about a meeting beside its content: the cover that is
/// drawn, the job that runs, and a card for what failed or is missing.
struct MeetingStateCards: View {
    enum Place { case underFacts, aboveTranscript }

    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var covers: CoverController
    @Environment(\.openSettings) private var openSettings

    private let meeting: RecentMeeting
    private let content: MeetingPageContent
    private let transcript: MeetingPageCommands.Part
    private let runs: [AfterSummaryStep]
    private let place: Place

    /// `transcript`: from one that is empty or can't be read no summary is
    /// written. `runs`: what a new summary starts.
    init(meeting: RecentMeeting, content: MeetingPageContent, transcript: MeetingPageCommands.Part = .unread,
         runs: [AfterSummaryStep], place: Place) {
        self.meeting = meeting
        self.content = content
        self.transcript = content.hasTranscriptFile ? transcript : .missing
        self.runs = runs
        self.place = place
    }

    var body: some View {
        let condition = controller.condition(of: meeting)
        let cards = place == .underFacts
            ? MeetingPageCards.underFacts(condition, transcript: transcript, hasSound: hasSound)
            : MeetingPageCards.aboveTranscript(condition, transcript: transcript)
        let cover = place == .underFacts ? coverState : nil
        let isWorking = place == .underFacts && condition.state.isWorking
        if cover != nil || isWorking || !cards.isEmpty {
            VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
                if let cover { coverLine(cover) }
                if isWorking {
                    MeetingWorkLine(state: condition.state, uploaded: condition.state == .transcribing ? controller.transcriptionProgress : nil)
                }
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    switch card {
                    case .note(let note): noteCard(note)
                    case .notTranscribed(let hasHeading, let hasSound): notTranscribedCard(hasHeading: hasHeading, hasSound: hasSound)
                    case .noSummary: noSummaryCard
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var hasSound: Bool {
        content.hasUnfinishedSound || RecordingController.meetingAudioURL(in: meeting.directory) != nil
    }

    // MARK: - Cover

    private enum CoverState { case drawing, failed(String) }

    private var coverState: CoverState? {
        guard covers.engine != nil else { return nil }
        if covers.isBusy(meeting.directory) { return .drawing }
        return covers.failure(for: meeting.directory).map(CoverState.failed)
    }

    @ViewBuilder
    private func coverLine(_ state: CoverState) -> some View {
        let hasPicture = meeting.coverImageURL != nil
        switch state {
        case .drawing:
            HStack(spacing: KleothMetrics.spacingS) {
                ProgressView().controlSize(.small)
                Text(MeetingText.coverDrawing(hasPicture: hasPicture))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .failed(let reason):
            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(KleothPalette.pendingTint)
                    .accessibilityHidden(true)
                Text(MeetingText.coverFailed(reason, hasPicture: hasPicture))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") {
                    guard !DemoMode.isOn else { return }
                    covers.draw([meeting])
                }
                .buttonStyle(.link)
                .fixedSize()
                .help(covers.engine.map { SettingsText.covers(engine: $0, summaryAI: controller.aiInUse(.summary)) } ?? "")
                Spacer(minLength: 0)
                DismissButton { covers.dismissFailure(in: meeting.directory) }
            }
        }
    }

    // MARK: - Cards

    /// A failure, or something to know. Only a failure has a sign.
    private func noteCard(_ note: MeetingNote) -> some View {
        let sign: Color? = switch note.kind {
        case .failure: KleothPalette.failureTint
        case .message: KleothPalette.pendingTint
        case .notSent, .outdatedSummary, .missingMicrophone, .damagedLane: nil
        }
        return StateCard(sign: sign, dismiss: { controller.dismiss(note, in: meeting.directory) }) {
            Text(note.title)
                .fontWeight(note.detail == nil ? .regular : .semibold)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = note.detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let retry = note.retry {
                if retry == .summarize, summaryAI == .notSetUp {
                    noAI(SettingsText.noAISetUp)
                } else {
                    tryAgain(retry, title: note.button)
                }
            }
        }
    }

    private func tryAgain(_ retry: MeetingRetry, title: String) -> some View {
        // As drawn: the click sends to nobody the lines don't name.
        let receiver = shownReceiver
        let source = retry == .summarize ? transcript : .readable
        let isOff = retry.obstacle(summary: controller.providerStatus?.summary, pick: controller.settings.effectiveProviderSettings.pick,
                                   hasCloudKey: controller.hasElevenLabsKey, transcript: source) != nil
        return sending(retry == .transcribeInCloud ? (controller.hasElevenLabsKey ? .again : .offered(hasKey: false)) : nil, from: source) {
            Button(title) {
                guard !DemoMode.isOn else { return }
                Task { await controller.retry(retry, meeting, receiver: receiver) }
            }
            .disabled(isOff)
        }
    }

    private func notTranscribedCard(hasHeading: Bool, hasSound: Bool) -> some View {
        let receiver = shownReceiver
        return StateCard {
            if hasHeading {
                Text(hasSound ? MeetingText.notTranscribed : "\(MeetingText.notTranscribed) \(MeetingText.noSound)")
                    .fontWeight(hasSound ? .semibold : .regular)
            } else if !hasSound {
                Text(MeetingText.noSound)
            }
            if hasSound {
                sending(.offered(hasKey: controller.hasElevenLabsKey)) {
                    Button("Transcribe On-device") {
                        guard !DemoMode.isOn else { return }
                        Task { await controller.transcribeOnDevice(meeting, receiver: receiver) }
                    }
                    Button("Fully Transcribe in the Cloud") {
                        guard !DemoMode.isOn else { return }
                        Task { await controller.fullyTranscribe(meeting, receiver: receiver) }
                    }
                    .disabled(!controller.hasElevenLabsKey)
                }
            }
            // A version that was put away survives a switch cut short.
            if !content.versions.isEmpty {
                KleothFlowLayout(spacing: KleothMetrics.spacingS) {
                    ForEach(content.versions, id: \.self) { tier in
                        Button("Restore \(TranscriptTier.label(tier)) Transcript") { controller.switchVariant(meeting, to: tier) }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private var noSummaryCard: some View {
        let receiver = shownReceiver
        let isOff = MeetingRetry.summarize.obstacle(summary: controller.providerStatus?.summary,
                                                    pick: controller.settings.effectiveProviderSettings.pick, hasCloudKey: false) != nil
        StateCard {
            if summaryAI == .notSetUp {
                noAI(SettingsText.noAI)
            } else {
                Text(MeetingText.noSummary)
                    .fontWeight(.semibold)
                sending(nil) {
                    Button("Write the Summary") {
                        guard !DemoMode.isOn else { return }
                        Task { await controller.summarize(meeting, receiver: receiver) }
                    }
                    .disabled(isOff)
                }
            }
        }
    }

    private func noAI(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings") {
                SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider)
                NSApplication.shared.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
        // Set up meanwhile.
        .task { await controller.refreshProviderStatus() }
    }

    /// Buttons that lead to a summary, and under them what goes to whom.
    /// `from`: the transcript it is written from, unless a new one is made.
    private func sending(_ cloud: MeetingText.CloudLine?, from transcript: MeetingPageCommands.Part = .readable, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingS) {
            KleothFlowLayout(spacing: KleothMetrics.spacingS) { buttons() }
            NewSummaryLines(cloud: cloud, transcript: transcript, runs: runs)
        }
        .padding(.top, 2)
        // The AI named is the one Automatic comes to now, not at launch.
        .task { await controller.refreshProviderStatus() }
    }

    /// The AI that would write a summary now.
    private var summaryAI: AIInUse { controller.aiInUse(.summary) }

    private var shownReceiver: SummaryReceiver {
        SummaryReceiver(summaryAI, localServer: controller.settings.effectiveProviderSettings.localServerURL)
    }
}

/// The lines of `MeetingText.newSummary`, grey, for a card and for "…".
struct NewSummaryLines: View {
    @EnvironmentObject private var controller: RecordingController

    private let cloud: MeetingText.CloudLine?
    private let transcript: MeetingPageCommands.Part
    private let runs: [AfterSummaryStep]
    private let isMenu: Bool

    /// `isMenu`: long lines are split, since a menu gets as wide as its
    /// longest one.
    init(cloud: MeetingText.CloudLine?, transcript: MeetingPageCommands.Part = .readable, runs: [AfterSummaryStep], isMenu: Bool = false) {
        self.cloud = cloud
        self.transcript = transcript
        self.runs = runs
        self.isMenu = isMenu
    }

    var body: some View {
        if isMenu {
            ForEach(Array(MeetingText.menuLines(lines).enumerated()), id: \.offset) { Text($0.element) }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(KleothFont.small)
            .foregroundStyle(.secondary)
        }
    }

    private var lines: [String] {
        let providers = controller.settings.effectiveProviderSettings
        return MeetingText.newSummary(
            ai: controller.aiInUse(.summary), localServer: providers.localServerURL, personalContext: controller.settings.personalContext,
            spellings: !AppConfig.dictionaryStore.sentTerms().isEmpty,
            obstacle: MeetingRetry.summarize.obstacle(
                summary: controller.providerStatus?.summary, pick: providers.pick, hasCloudKey: controller.hasElevenLabsKey,
                transcript: transcript),
            cloud: cloud, runs: runs)
    }
}

/// In the place of a part of the meeting: it can't be read, or no words were
/// heard. `file`: shown in Finder; `savedText`: what its Markdown file says.
struct MeetingPartNotice: View {
    private let text: String
    private let savedText: String?
    private let file: URL?

    init(_ text: String, savedText: String? = nil, file: URL? = nil) {
        self.text = text
        self.savedText = savedText
        self.file = file
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                Text(text)
                    .foregroundStyle(.secondary)
                if let file {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .buttonStyle(.link)
                }
            }
            if let savedText {
                Text(savedText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What runs on this meeting now, with a bar during its upload.
private struct MeetingWorkLine: View {
    let state: MeetingState
    /// The queue runs one job at a time, so the upload is this meeting's.
    let uploaded: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            HStack(spacing: KleothMetrics.spacingS) {
                if state == .waiting {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                } else if uploaded == nil {
                    ProgressView().controlSize(.small)
                }
                Text(uploaded.map { "\(words) \(Int($0 * 100))%" } ?? words)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let uploaded {
                ProgressView(value: uploaded)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        // Said when it changes, not each percent.
        .onChange(of: words, initial: true) { _, words in
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
            )
        }
    }

    /// Never the shared status line, which may be about another meeting.
    private var words: String {
        if state == .waiting { return SettingsText.waiting }
        return uploaded == nil ? state.words ?? "" : "Uploading to ElevenLabs…"
    }
}

/// The one style of a state's card.
private struct StateCard<Content: View>: View {
    var sign: Color?
    var dismiss: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
            if let sign {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(sign)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) { content }
            Spacer(minLength: 0)
            if let dismiss { DismissButton(action: dismiss) }
        }
        .padding(KleothMetrics.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct DismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }
}
