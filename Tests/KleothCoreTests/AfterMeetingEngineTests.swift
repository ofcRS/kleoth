import Foundation
import Testing
@testable import KleothCore

@Suite struct AfterMeetingEngineTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = AfterMeetingFixture.start
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    func engine(_ settings: AfterMeetingSettings, clock: Clock, runner: any ProcessRunner = MockProcessRunner(stdout: ""),
                transport: any HTTPTransport = MockTransport(outcomes: []), reminders: (any RemindersBackend)? = nil) -> AfterMeetingEngine {
        AfterMeetingEngine(settings: settings, userName: "", runner: runner, transport: transport, reminders: reminders,
                           inheritedEnvironment: ["HOME": "/Users/invented"], now: { clock.now })
    }

    func executable(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("hook")
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func anAutomaticStartHappensOnceAndByHandAlways() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let clock = Clock()
        let engine = engine(AfterMeetingSettings(), clock: clock)
        #expect(try engine.begin(.command, in: dir, trigger: .automatic)?.state == .pending)
        #expect(try engine.begin(.command, in: dir, trigger: .automatic) == nil)
        clock.advance(60)
        let again = try engine.begin(.command, in: dir, trigger: .byHand)
        #expect(again?.trigger == .byHand && again?.queuedAt == clock.now)
    }

    @Test func anAttemptIsCountedThenRecorded() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = try executable(in: library.root).path
        let clock = Clock()
        let runner = MockProcessRunner(results: [
            .success(ProcessResult(stdout: Data(), stderr: Data("asleep\n".utf8), status: 75)),
            .success(ProcessResult(stdout: Data("delivered\n".utf8), stderr: Data(), status: 0)),
        ])
        let engine = engine(settings, clock: clock, runner: runner)
        try engine.begin(.command, in: dir, trigger: .automatic)

        let first = await engine.attempt(.command, in: dir)
        #expect(first?.state == .pending && first?.attempts == 1)
        #expect(first?.lastError == "Exit 75: asleep")
        #expect(first?.nextAttemptAt == clock.now.addingTimeInterval(60))
        #expect(AfterMeetingStore().load(in: dir)[.command] == first)

        clock.advance(60)
        let second = await engine.attempt(.command, in: dir)
        #expect(second?.state == .done && second?.attempts == 2 && second?.detail == "delivered")
        #expect(runner.calls.map { $0.environment["KLEOTH_ATTEMPT"] } == ["1", "2"])
        // Nothing pending any more: no third run.
        #expect(await engine.attempt(.command, in: dir) == nil)
        #expect(runner.calls.count == 2)
    }

    @Test func aMeetingWithoutASummaryFailsAndAGoneFolderIsLeftAlone() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let bare = try library.meeting("meeting-2026-01-02-090000", title: "No summary yet")
        let clock = Clock()
        let engine = engine(AfterMeetingSettings(), clock: clock)
        try engine.begin(.notes, in: bare, trigger: .byHand)
        let failed = await engine.attempt(.notes, in: bare)
        #expect(failed?.state == .failed && failed?.lastError == "This meeting has no summary yet.")

        let gone = library.root.appendingPathComponent("meeting-2026-01-03-090000")
        #expect(await engine.attempt(.notes, in: gone) == nil)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    @Test func remindersNeedTheAppAndRememberWhatTheyMade() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let clock = Clock()
        let cli = engine(AfterMeetingSettings(), clock: clock)
        try cli.begin(.reminders, in: dir, trigger: .byHand)
        let refused = await cli.attempt(.reminders, in: dir)
        #expect(refused?.state == .failed)
        #expect(refused?.lastError?.contains("Kleoth app only") == true)

        let backend = FakeRemindersBackend()
        let app = engine(AfterMeetingSettings(), clock: clock, reminders: backend)
        try app.begin(.reminders, in: dir, trigger: .byHand)
        let done = await app.attempt(.reminders, in: dir)
        // "Sam Invented" is speaker_0: the fixture's two items are theirs and Alex's.
        #expect(done?.state == .done && done?.detail == "1 reminder added to “Kleoth”")
        #expect(done?.reminders?.count == 1)
        try app.begin(.reminders, in: dir, trigger: .byHand)
        let again = await app.attempt(.reminders, in: dir)
        #expect(again?.detail == "Nothing new: 1 already in Reminders")
        #expect(backend.created.count == 1)
    }

    @Test func theNoteRemembersItsFileAcrossRounds() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        var settings = AfterMeetingSettings()
        settings.notesFolder = vault.path
        let engine = engine(settings, clock: Clock())
        try engine.begin(.notes, in: dir, trigger: .automatic)
        let first = await engine.attempt(.notes, in: dir)
        #expect(first?.state == .done)
        let file = try #require(first?.noteFile)
        try engine.begin(.notes, in: dir, trigger: .byHand)
        let second = await engine.attempt(.notes, in: dir)
        #expect(second?.noteFile == file)
        #expect(second?.detail == "Note up to date: \(file)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.path) == [file])
    }

    @Test func theRecordHoldsNoContent() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        var settings = AfterMeetingSettings()
        settings.notesFolder = vault.path
        settings.webhookURL = "https://hooks.example.test/k"
        settings.webhookSecret = "invented-secret"
        let transport = MockTransport(outcomes: [.success(Data(), MockTransport.httpResponse(url: URL(string: "https://hooks.example.test/k")!, statusCode: 200))])
        let engine = engine(settings, clock: Clock(), transport: transport, reminders: FakeRemindersBackend())
        for action in [AfterMeetingAction.notes, .reminders, .webhook] {
            try engine.begin(action, in: dir, trigger: .byHand)
            _ = await engine.attempt(action, in: dir)
        }
        let text = try String(contentsOf: AfterMeetingStore().url(in: dir), encoding: .utf8)
        for secret in ["invented-secret", "Send the invented agenda", "An invented plan", "Hello there", "hooks.example.test"] {
            #expect(!text.contains(secret), "\(secret)")
        }
    }
}
