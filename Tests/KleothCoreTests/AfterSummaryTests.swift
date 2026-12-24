import Foundation
import Testing
@testable import KleothCore

/// What a new summary sets off: the page names it before the click.
@Suite struct AfterSummaryTests {
    private let now = Date(timeIntervalSince1970: 1_767_607_200)

    private func entry(_ state: AfterMeetingEntry.State, attempts: Int = 1, next: TimeInterval? = nil,
                       error: String? = nil) -> AfterMeetingEntry {
        AfterMeetingEntry(state: state, trigger: .automatic, attempts: attempts, queuedAt: now,
                          nextAttemptAt: next.map(now.addingTimeInterval), lastError: error)
    }

    private func steps(_ enabled: [AfterMeetingAction], _ entries: [AfterMeetingAction: AfterMeetingEntry],
                       unreadable: [AfterMeetingAction: AfterMeetingEntry] = [:]) -> [AfterSummaryStep] {
        AfterMeetingPlan.afterSummary(enabled: enabled, record: .init(entries: entries, unreadable: unreadable), cover: nil)
    }

    @Test func whatWaitsAndWhatNeverRanBothRun() {
        #expect(steps([.prompt, .agent, .webhook, .notes],
                      [.notes: entry(.done), .webhook: entry(.pending, attempts: 0), .agent: entry(.pending, next: 7_200)])
            == [.action(.webhook), .action(.agent), .action(.prompt)])
    }

    @Test func whatIsOffOrFailedDoesNot() {
        #expect(steps([.notes, .command], [.webhook: entry(.pending), .notes: entry(.failed, error: "HTTP 404")],
                      unreadable: [.command: entry(.failed)]).isEmpty)
        #expect(steps([], [:]).isEmpty)
        // A failure of 0.7.2 and older that only said a value was missing never ran.
        #expect(steps([.notes], [.notes: entry(.failed, error: "No notes folder is set")]) == [.action(.notes)])
    }

    @Test func aRoundAtItsLastAttemptDoesNot() {
        #expect(steps([.webhook], [.webhook: entry(.pending, attempts: AfterMeetingRetry.maximumAttempts)]).isEmpty)
        #expect(steps([.webhook], [.webhook: entry(.pending, attempts: AfterMeetingRetry.maximumAttempts - 1)]) == [.action(.webhook)])
    }

    @Test func theCoverComesFirst() {
        #expect(AfterMeetingPlan.afterSummary(enabled: [.webhook], record: .init(), cover: .codex)
            == [.cover(.codex), .action(.webhook)])
        #expect(AfterMeetingPlan.afterSummary(enabled: [], record: .init(), cover: nil).isEmpty)
        #expect([CoverEngine.codex, .openRouter, .localServer].map { AfterSummaryStep.cover($0).title }
            == ["Cover by Codex", "Cover by OpenRouter", "Cover by your local server"])
        #expect(AfterSummaryStep.action(.agent).title == "Your agent")
    }

    /// The steps named are the ones the engine then runs.
    @Test func whatIsNamedIsWhatIsQueued() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library), store = AfterMeetingStore()
        try store.save(entry(.pending, next: 7_200), for: .webhook, in: dir)
        try store.save(entry(.done), for: .notes, in: dir)
        let enabled: [AfterMeetingAction] = [.notes, .webhook, .command]
        let named = AfterMeetingPlan.afterSummary(enabled: enabled, record: store.load(in: dir), cover: nil)
        let engine = AfterMeetingEngine(settings: .init(), runner: MockProcessRunner(stdout: ""), transport: MockTransport(outcomes: []),
                                        inheritedEnvironment: [:], now: { [now] in now })
        for action in AfterMeetingPlan.automatic(enabled: enabled, record: store.load(in: dir)) {
            try engine.begin(action, in: dir, trigger: .automatic)
        }
        let queued = AfterMeetingPlan.due(record: store.load(in: dir), enabled: enabled, now: now).map(\.action)
        #expect(named == [.action(.webhook), .action(.command)] && Set(queued) == [.webhook, .command])
    }

    @Test func acceptsAutomaticCover() throws {
        let library = try LibraryFixture(), store = CoverStore()
        defer { library.remove() }
        let dir = try library.meeting("meeting-2026-01-05-100000")
        #expect(store.acceptsAutomaticCover(in: dir))                   // without a summary too
        #expect(!store.isEligibleForAutomaticCover(in: dir))
        for (name, text) in [("cover.jpg", "x"), ("cover.png", "x"), ("cover.json", "{}"), ("cover.json", "{ broken")] {
            let url = dir.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            #expect(!store.acceptsAutomaticCover(in: dir), "\(name)")
            try FileManager.default.removeItem(at: url)
        }
    }
}
