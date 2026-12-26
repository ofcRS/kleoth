import Foundation
import KleothCapture
import KleothCore

/// The meeting that records and those being saved, for the window and the menu bar. One per folder: a new meeting can start while the last
/// one is saved. What the capture says is only put down here; everything else happens later, off the recording's start.
@MainActor final class LiveCalls: ObservableObject {
    static let shared = LiveCalls()

    /// Newest first.
    @Published private(set) var calls: [LiveCall] = []
    /// Ended ones the window's page still shows.
    private var ended: Set<LiveCall.ID> = []
    private weak var recording: RecordingController?

    private init() {}

    /// The one that records.
    var current: LiveCall? { calls.first { !$0.isSaving } }
    func call(_ id: LiveCall.ID?) -> LiveCall? { id.flatMap { id in calls.first { $0.id == id } } }

    func follow(_ recording: RecordingController) {
        guard self.recording == nil else { return }
        self.recording = recording
        recording.addCaptureObserver { [weak self] event in self?.handle(event) }
    }

    func handle(_ event: MeetingCaptureEvent) {
        switch event {
        case .started(let since, let directory):
            calls.insert(LiveCall(folder: directory, since: since), at: 0)
            let id = LiveCall.id(directory)
            Task { [weak self] in
                self?.refresh(id)
                // The start has its first seconds for itself.
                try? await Task.sleep(for: .seconds(2))
                await self?.readCalendar(id)
                // The call's app is often known only now.
                try? await Task.sleep(for: .seconds(28))
                self?.refresh(id)
            }
        case .finalizing(let directory):
            let id = LiveCall.id(directory)
            change(id) { $0.isSaving = true }
            MainWindow.shared.callIsSaving(id)
        case .saved(let directory, _, _):
            endsLater(LiveCall.id(directory))
        case .stopFailed(_, let directory):
            endsLater(directory.map { LiveCall.id($0) })
        }
    }

    /// `stop()` finishes this turn first: the folder's marks and the list.
    private func endsLater(_ id: LiveCall.ID?) {
        Task { [weak self] in
            guard let self else { return }
            // Nothing recorded: the one that seemed to.
            let gone = id ?? current?.id
            if let gone {
                ended.insert(gone)
                change(gone) { $0.isSaving = true }
            }
            recording?.loadRecentMeetings()
            MainWindow.shared.callEnded(id)
            forgetEnded()
        }
    }

    /// Those the page has left.
    func forgetEnded() {
        let gone = ended.filter { $0 != MainWindow.shared.place.folder }
        guard !gone.isEmpty else { return }
        calls.removeAll { gone.contains($0.id) }
        ended.subtract(gone)
    }

    /// Its app and its event, as far as they are known by now. Reads nothing.
    func refresh(_ id: LiveCall.ID) {
        guard let facts = recording?.liveMeetingFacts(), LiveCall.id(facts.directory) == id else { return }
        take(facts, id)
    }

    /// The meeting's one read, or the answer it already has.
    func readCalendar(_ id: LiveCall.ID) async {
        guard let recording, let call = call(id), !call.isSaving else { return }
        guard recording.calendarAuthorized else { return refresh(id) }
        guard let facts = await recording.liveMeetingFactsLookingUpCalendar(), LiveCall.id(facts.directory) == id else { return }
        take(facts, id)
    }

    private func take(_ facts: RecordingController.LiveMeetingFacts, _ id: LiveCall.ID) {
        change(id) {
            $0.app = facts.context.service ?? facts.context.appName ?? $0.app
            $0.event = facts.pageEvent ?? $0.event
        }
    }

    private func change(_ id: LiveCall.ID, _ change: (inout LiveCall) -> Void) {
        guard let index = calls.firstIndex(where: { $0.id == id }) else { return }
        var call = calls[index]
        change(&call)
        if call != calls[index] { calls[index] = call }
    }

    /// The name of the microphone the recording was started with, asked for off the main thread; nil when it isn't known.
    func microphone(of id: LiveCall.ID) async -> String? {
        guard let facts = recording?.liveMeetingFacts(), LiveCall.id(facts.directory) == id else { return nil }
        let device = facts.inputDeviceId
        return await Task.detached(priority: .utility) { InputDevices.resolvedName(for: device) }.value
    }

    /// Only for a demo's pictures.
    func showInDemo(_ calls: [LiveCall]) {
        guard DemoMode.isOn else { return }
        self.calls = calls
        ended = []
    }
}
