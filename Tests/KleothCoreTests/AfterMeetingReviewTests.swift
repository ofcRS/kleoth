import Foundation
import Testing
@testable import KleothCore

/// The independent review's findings (design §14), each pinned. Invented
/// meetings, invented scripts, local listeners only.
@Suite struct AfterMeetingReviewTests {
    typealias Clock = AfterMeetingEngineTests.Clock

    func engine(_ settings: AfterMeetingSettings, clock: Clock, runner: any ProcessRunner = MockProcessRunner(stdout: ""),
                transport: any HTTPTransport = MockTransport(outcomes: []), reminders: (any RemindersBackend)? = nil) -> AfterMeetingEngine {
        AfterMeetingEngine(settings: settings, userName: "", runner: runner, transport: transport, reminders: reminders,
                           inheritedEnvironment: ["HOME": "/Users/invented"], now: { clock.now })
    }

    func script(_ body: String, in dir: URL, name: String = "hook") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: 1 — a timeout is a timeout, whoever wins the race

    /// Real children that die at once on SIGTERM, several at a time (a busy
    /// pool is when the exit-wait wins the race against the timeout task's
    /// throw: status 15 instead of a timeout). Kept to 16: more spawns burn
    /// enough of this process's CPU to trip `ProcessRunnerTests`' idle check,
    /// which runs alongside; the next test makes the race certain anyway.
    @Test func aTimedOutProcessAlwaysThrowsTimedOut() async {
        let statuses = await Self.timedOutRuns(FoundationProcessRunner(), count: 16)
        #expect(statuses.isEmpty, "a timed-out run returned exit statuses \(statuses)")
    }

    /// The same race made certain: the timeout task waits a moment between
    /// SIGTERM and its throw, so the child's exit always lands first.
    @Test func aTimedOutProcessThrowsTimedOutEvenWhenItsExitLandsFirst() async {
        var runner = FoundationProcessRunner()
        runner.raceWindowForTests = 0.3
        let statuses = await Self.timedOutRuns(runner, count: 4)
        #expect(statuses.isEmpty, "a timed-out run returned exit statuses \(statuses)")
    }

    static func timedOutRuns(_ runner: FoundationProcessRunner, count: Int) async -> [Int32] {
        await withTaskGroup(of: Int32?.self) { group in
            for _ in 0..<count {
                group.addTask {
                    do {
                        return try await runner.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                    stdin: nil, environment: [:], timeout: 0.1).status
                    } catch {
                        return error as? ProviderError == .timedOut ? nil : -1
                    }
                }
            }
            var returned: [Int32] = []
            for await status in group { if let status { returned.append(status) } }
            return returned
        }
    }

    // MARK: 2 — the cap holds before running

    @Test func aRoundPastItsCapIsFailedWithoutRunning() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = try script("exit 0", in: library.root).path
        let clock = Clock()
        let runner = MockProcessRunner(stdout: "")
        // A round whose attempts never finished (the app crashed mid-run, again and again).
        try AfterMeetingStore().save(AfterMeetingEntry(trigger: .automatic, attempts: 9, queuedAt: clock.now), for: .command, in: dir)

        let entry = try #require(await engine(settings, clock: clock, runner: runner).attempt(.command, in: dir))
        #expect(runner.calls.isEmpty)
        #expect(entry.state == .failed)
        #expect(entry.attempts == 9)
        #expect(entry.lastError?.contains("Stopped after 9 attempts that did not finish") == true)
    }

    // MARK: 4 — output is bounded

    @Test func outputIsCappedToItsTail() async throws {
        let runner = FoundationProcessRunner(outputLimit: 64 * 1024)
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "dd if=/dev/zero bs=65536 count=32 2>/dev/null; echo END"],    // 2 MB: trimmed many times
            stdin: nil, environment: [:], timeout: 30)
        #expect(result.status == 0)
        #expect(result.stdout.count <= 64 * 1024)
        #expect(result.stdoutText.hasSuffix("END\n"))
    }

    @Test func theEnginesRunnerKeepsOnlyATail() {
        let runner = AfterMeetingEngine(settings: AfterMeetingSettings()).runner as? FoundationProcessRunner
        #expect(runner?.outputLimit == 64 * 1024)
    }

    // MARK: 7 — the webhook's delivery id, Retry-After, and its reply

    func response(_ status: Int, headers: [String: String] = [:]) -> MockTransport.Outcome {
        .success(Data(), MockTransport.httpResponse(url: URL(string: "https://hooks.example.test/k")!, statusCode: status, headers: headers))
    }

    @Test func eachDeliveryHasItsOwnIdKeptAcrossItsRetries() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.webhookEnabled = true
        settings.webhookURL = "https://hooks.example.test/k"
        let clock = Clock()
        let transport = MockTransport(outcomes: [response(204), response(503), response(204)])
        let engine = engine(settings, clock: clock, transport: transport)

        try engine.begin(.webhook, in: dir, trigger: .automatic)
        _ = await engine.attempt(.webhook, in: dir)
        // Run Again within the same second as the round it replaces, then its retry.
        try engine.begin(.webhook, in: dir, trigger: .byHand)
        _ = await engine.attempt(.webhook, in: dir)
        clock.advance(60)
        _ = await engine.attempt(.webhook, in: dir)

        let ids = transport.recordedRequests.map { $0.value(forHTTPHeaderField: "X-Kleoth-Delivery") ?? "" }
        #expect(ids.count == 3)
        #expect(ids[0] != ids[1], "Run Again is a new delivery")
        #expect(ids[1] == ids[2], "a retry keeps its delivery id")
        #expect(!ids[0].isEmpty)
    }

    @Test func retryAfterIsHonouredWithinTheTable() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.webhookEnabled = true
        settings.webhookURL = "https://hooks.example.test/k"
        let clock = Clock()
        let transport = MockTransport(outcomes: [
            response(429, headers: ["Retry-After": "3600"]),
            response(503, headers: ["Retry-After": "999999"]),
        ])
        let engine = engine(settings, clock: clock, transport: transport)
        try engine.begin(.webhook, in: dir, trigger: .automatic)

        let first = await engine.attempt(.webhook, in: dir)
        #expect(first?.nextAttemptAt == clock.now.addingTimeInterval(3600))
        clock.advance(3600)
        let second = await engine.attempt(.webhook, in: dir)
        #expect(second?.nextAttemptAt == clock.now.addingTimeInterval(AfterMeetingRetry.delays.last!))
    }

    @Test func theRepliesBodyIsReadOnlyAFewKilobytesDeep() async throws {
        let big = String(repeating: "x", count: 1_048_576)
        let server = try OneShotHTTPServer(response: "HTTP/1.1 500 Internal Server Error\r\nContent-Length: \(big.utf8.count)\r\nConnection: close\r\n\r\n\(big)")
        defer { server.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/hook")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await AfterMeetingWebhook.transport.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 500)
        #expect(data.count <= 8_192)
    }

    // MARK: 8 — a full path means a full path

    @Test func aRelativeCommandOrNotesFolderIsRefused() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = "bin/invented-hook"
        settings.notesEnabled = true
        settings.notesFolder = "Notes/Invented Vault"
        let clock = Clock()
        let engine = engine(settings, clock: clock)
        try engine.begin(.command, in: dir, trigger: .automatic)
        try engine.begin(.notes, in: dir, trigger: .automatic)
        let command = await engine.attempt(.command, in: dir)
        let notes = await engine.attempt(.notes, in: dir)
        #expect(command?.state == .failed)
        #expect(command?.lastError?.contains("must be a full path") == true)
        #expect(notes?.state == .failed)
        #expect(notes?.lastError?.contains("must be a full path") == true)
    }

    // MARK: 10 — nothing personal leaves in the webhook or lands in the note

    @Test func personalContextStaysOnThisMac() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try library.meeting(
            "meeting-2026-02-04-100000", title: "Invented planning", startedAt: "2026-02-04T12:00:00Z",
            participants: ["Alice Example", "carol@example.invalid"], duration: nil,
            summary: LibraryFixture.summary(
                tldr: "Mail dave@example.invalid the plan.", overview: "Nothing here is real.",
                actionItems: [("erin@example.invalid", "Send the invented agenda", nil)]),
            turns: [.init(speaker: "speaker_0", start: 0, text: "write to frank@example.invalid")],
            speakers: ["speaker_0": "You", "speaker_1": "gina@example.invalid"],
            context: [
                "calendar_title": "Invented planning",
                "calendar_event_id": "invented-event-id",
                "calendar_series_key": "invented-series-key",
                "calendar_name": "Invented calendar",
                "calendar_attendees": [["name": "Alice Example", "email": "alice@example.invalid", "is_user": false, "status": "accepted"]],
                "calendar_organizer": ["name": "Bob Sample", "email": "bob@example.invalid", "is_user": false],
                "calendar_notes": "Invented notes: passcode 123456",
            ])
        try library.write(["block": "invented recorded block zebra"], to: dir.appendingPathComponent("context.json"))
        let context = library.root.appendingPathComponent("context", isDirectory: true)
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        try Data("# Me\ninvented profile giraffe".utf8).write(to: context.appendingPathComponent("me.md"))
        var meeting = try AfterMeetingMeeting.load(from: dir)
        meeting.metadata.cost = CostBreakdown(transcriptionUSD: 0.4242, summaryUSD: 0.0137)

        let body = String(decoding: try AfterMeetingWebhook.body(meeting, includeTranscript: true, deliveryId: "d"), as: UTF8.self)
        let note = AfterMeetingNote.render(meeting, includeTranscript: true)
        let reminder = AfterMeetingReminders.draft(
            for: meeting.summary.actionItems[0], meeting: meeting, userNames: ["you"])
        for (name, text) in [("webhook", body), ("note", note), ("reminder", reminder.notes + reminder.title)] {
            for secret in ["@example.invalid", "Invented notes", "123456", "invented-event-id", "invented-series-key",
                           "Invented calendar", "zebra", "giraffe", "0.4242", "0.0137"] {
                #expect(!text.contains(secret), "\(name) holds \(secret)")
            }
        }
        // The people are still named: by the part before the @.
        #expect(body.contains("\"carol\""))
        #expect(note.contains("- \"carol\""))
    }

    // MARK: 13 — an entry Kleoth cannot read still counts as run

    @Test func anUnreadableEntryCountsAsRunAndKeepsItsReminders() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let agenda = AfterMeetingReminders.itemKey(ActionItem(owner: "You", task: "Send the invented agenda"))
        // A newer Kleoth's state this one does not know, with the reminders it made.
        let raw: [String: Any] = ["version": 1, "actions": [
            "reminders": ["state": "running", "trigger": "automatic", "attempts": 1, "queued_at": "2026-01-01T10:00:00Z",
                          "reminders": [["item_key": agenda, "reminder_id": "invented-reminder"]], "future_key": true],
        ]]
        try JSONSerialization.data(withJSONObject: raw).write(to: dir.appendingPathComponent("actions.json"))

        let record = AfterMeetingStore().load(in: dir)
        #expect(AfterMeetingPlan.automatic(enabled: [.reminders, .notes], record: record) == [.notes])

        // Run Again keeps what it made: no second reminder for the agenda.
        let backend = FakeRemindersBackend()
        var settings = AfterMeetingSettings()
        settings.remindersEnabled = true
        let clock = Clock()
        let engine = engine(settings, clock: clock, reminders: backend)
        try engine.begin(.reminders, in: dir, trigger: .byHand)
        let entry = await engine.attempt(.reminders, in: dir)
        #expect(entry?.state == .done)
        #expect(!backend.created.contains { $0.draft.itemKey == agenda })
        #expect(entry?.reminders?.contains { $0.reminderId == "invented-reminder" } == true)
    }

    @Test func anotherActionsWriteKeepsAnUnreadableEntryVerbatim() throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        let raw: [String: Any] = ["version": 1, "actions": ["webhook": ["state": "sent-somewhere", "future_key": [1, 2]]]]
        try JSONSerialization.data(withJSONObject: raw).write(to: dir.appendingPathComponent("actions.json"))
        try AfterMeetingStore().save(AfterMeetingEntry(trigger: .automatic, queuedAt: AfterMeetingFixture.start), for: .notes, in: dir)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("actions.json"))) as? [String: Any])
        let webhook = (object["actions"] as? [String: Any])?["webhook"] as? [String: Any]
        #expect(webhook?["state"] as? String == "sent-somewhere")
        #expect(webhook?["future_key"] as? [Int] == [1, 2])
    }

    // MARK: 3 — a timeout or the app's quit stops the command's whole group

    /// Whether `pid` is gone, waiting up to `seconds` (an orphan is reaped by launchd).
    static func isGone(_ pid: pid_t, within seconds: TimeInterval = 3) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    static func pid(in file: URL, within seconds: TimeInterval = 5) async -> pid_t? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @Test func aTimeoutStopsWhatTheCommandStarted() async throws {
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let pidFile = tools.appendingPathComponent("child.pid")
        let hook = try script("/bin/sleep 30 &\necho $! > '\(pidFile.path)'\nwait", in: tools)
        // Long enough for the shell to start its child on a busy test run.
        let run = Task {
            try await FoundationProcessRunner().run(executable: hook, arguments: [], stdin: nil, environment: [:],
                                                    timeout: 4, currentDirectory: nil)
        }
        let child = try #require(await Self.pid(in: pidFile, within: 4))
        let result = await run.result
        guard case .failure(let error) = result else { Issue.record("expected a timeout, got \(result)"); return }
        #expect(error as? ProviderError == .timedOut)
        #expect(await Self.isGone(child), "the command's own child \(child) outlived its timeout")
    }

    @Test func theAppsQuitStopsARunningCommandAndItsChildren() async throws {
        let tools = try AfterMeetingFixture.temporaryFolder("hook")
        defer { try? FileManager.default.removeItem(at: tools) }
        let pidFile = tools.appendingPathComponent("child.pid")
        let hook = try script("/bin/sleep 30 &\necho $! > '\(pidFile.path)'\nwait", in: tools)
        let registry = ProcessGroupRegistry()
        let runner = FoundationProcessRunner(registry: registry)
        let run = Task {
            try await runner.run(executable: hook, arguments: [], stdin: nil, environment: [:], timeout: 30, currentDirectory: nil)
        }
        let child = try #require(await Self.pid(in: pidFile))
        #expect(registry.count == 1)
        registry.stopAll(grace: 0.5)    // what applicationWillTerminate does, synchronously
        #expect(await Self.isGone(child))
        let result = await run.result
        guard case .failure(let error) = result, error is CancellationError else {
            Issue.record("expected a cancelled run, got \(result)"); return
        }
        // Nothing new starts once the app is quitting.
        await #expect(throws: CancellationError.self) {
            try await runner.run(executable: hook, arguments: [], stdin: nil, environment: [:], timeout: 5, currentDirectory: nil)
        }
    }

    @Test func aTestsSampleFolderLeftByAQuitIsRemoved() throws {
        let temp = try AfterMeetingFixture.temporaryFolder("tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        let left = temp.appendingPathComponent("\(AfterMeetingSample.folderPrefix)invented")
        _ = try AfterMeetingSample.write(in: left)
        let other = temp.appendingPathComponent("someone-elses")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        AfterMeetingSample.removeLeftovers(in: temp)
        #expect(!FileManager.default.fileExists(atPath: left.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: 6 — what a program or a receiver printed is kept short and scrubbed

    @Test func aFailuresLineIsScrubbedAndASuccessKeepsNothing() {
        let said = "posting for carol@example.invented failed: token=abcdef0123456789 key "
            + String(repeating: "x", count: 40) + " " + String(repeating: "long ", count: 80)
        guard case .permanent(let line) = AfterMeetingCommand.outcome(status: 1, stdout: "", stderr: "first\n\(said)\n") else {
            Issue.record("expected permanent"); return
        }
        #expect(line.hasPrefix("Exit 1: posting for "))
        #expect(!line.contains("@example.invented") && !line.contains("abcdef0123456789") && !line.contains("xxxxxxxx"))
        #expect(line.count <= AfterMeetingText.outputLineLimit + 10)
        #expect(!line.contains("\n"))
        #expect(AfterMeetingCommand.outcome(status: 0, stdout: "secret summary text\n", stderr: "") == .done("Exit 0"))

        #expect(AfterMeetingWebhook.outcome(status: 200, reply: Data("welcome, carol@example.invented".utf8)) == .done("HTTP 200"))
        guard case .transient(let reply, _) = AfterMeetingWebhook.outcome(
            status: 500, reply: Data("trace\nfailed for carol@example.invented ".utf8) + Data(String(repeating: "y ", count: 400).utf8))
        else { Issue.record("expected transient"); return }
        #expect(!reply.contains("@example.invented"))
        #expect(reply.count <= "HTTP 500: ".count + 80)
    }

    // MARK: 11 — a failure of an action that is off leaves no mark; Dismiss clears one

    @Test func onlyAFailureOfAnActionThatIsOnIsMarkedAndDismissClearsIt() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.webhookEnabled = true
        settings.webhookURL = "http://hooks.example.test/k"    // refused: fails for good
        let clock = Clock()
        let engine = engine(settings, clock: clock)
        try engine.begin(.webhook, in: dir, trigger: .automatic)
        #expect(await engine.attempt(.webhook, in: dir)?.state == .failed)

        var record = AfterMeetingStore().load(in: dir)
        #expect(record.failedActions(among: [.webhook]) == [.webhook])
        #expect(record.failedActions(among: [.notes]).isEmpty)    // turned off since: no mark

        let dismissed = try engine.dismiss(.webhook, in: dir)
        #expect(dismissed?.dismissedAt == clock.now)
        record = AfterMeetingStore().load(in: dir)
        #expect(record.failedActions(among: [.webhook]).isEmpty)
        #expect(record[.webhook]?.state == .failed)                // kept: nothing starts again by itself
        #expect(AfterMeetingPlan.automatic(enabled: [.webhook], record: record).isEmpty)
        // A new round clears the dismissal.
        let again = try #require(try engine.begin(.webhook, in: dir, trigger: .byHand))
        #expect(again.dismissedAt == nil)
    }

    // MARK: 12 — one meeting, one process at a time

    @Test func aMeetingBusyElsewhereIsSkipped() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = try script("exit 0", in: library.root).path
        let runner = MockProcessRunner(stdout: "")
        let engine = engine(settings, clock: Clock(), runner: runner)
        try engine.begin(.command, in: dir, trigger: .automatic)

        // Another process (the CLI) holds the meeting's run lock.
        let held = try #require(AfterMeetingLock(dir.appendingPathComponent(AfterMeetingStore.runLockName), wait: false))
        #expect(await engine.run(.command, in: dir) == .runningElsewhere)
        #expect(try await engine.runByHand(.command, in: dir, retries: false) == .runningElsewhere)
        #expect(runner.calls.isEmpty)
        #expect(AfterMeetingStore().load(in: dir)[.command]?.attempts == 0)    // not counted, no new round
        #expect(AfterMeetingStore().load(in: dir)[.command]?.trigger == .automatic)
        held.release()

        #expect(await engine.attempt(.command, in: dir)?.state == .done)
        #expect(runner.calls.count == 1)
    }

    /// A folder Kleoth can't write in is not "busy elsewhere" (which the app
    /// would look at again every minute, forever).
    @Test func aFolderWithoutALockIsNotBusy() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.commandEnabled = true
        settings.commandPath = try script("exit 0", in: library.root).path
        let engine = engine(settings, clock: Clock())
        try engine.begin(.command, in: dir, trigger: .automatic)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(AfterMeetingStore.runLockName))
        chmod(dir.path, 0o500)
        defer { chmod(dir.path, 0o755) }
        guard case .unavailable = AfterMeetingLock.tryLock(dir.appendingPathComponent(AfterMeetingStore.runLockName)) else {
            Issue.record("expected unavailable"); return
        }
        #expect(await engine.run(.command, in: dir) != .runningElsewhere)
    }

    // MARK: 15 — a folder macOS (or its permissions) keeps Kleoth out of

    @Test func aFolderKleothMayNotWriteInFailsNamingIt() throws {
        let root = try AfterMeetingFixture.temporaryFolder("vault")
        defer {
            chmod(root.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        let readOnly = root.appendingPathComponent("Read only")
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        chmod(readOnly.path, 0o500)
        defer { chmod(readOnly.path, 0o755) }
        var settings = AfterMeetingSettings()
        settings.notesFolder = readOnly.path
        let result = AfterMeetingNote.write(AfterMeetingFixture.meeting(), settings: settings, previousFile: nil, previousHash: nil)
        guard case .permanent(let line) = result.outcome else { Issue.record("\(result.outcome)"); return }
        #expect(line.contains("isn't allowed") && line.contains(readOnly.path))

        // Inside a folder it may not even look into: the same, not "isn't there".
        let shut = root.appendingPathComponent("Shut")
        try FileManager.default.createDirectory(at: shut.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        chmod(shut.path, 0o000)
        defer { chmod(shut.path, 0o755) }
        settings.notesFolder = shut.appendingPathComponent("Inner").path
        let inner = AfterMeetingNote.write(AfterMeetingFixture.meeting(), settings: settings, previousFile: nil, previousHash: nil)
        guard case .permanent(let innerLine) = inner.outcome else { Issue.record("\(inner.outcome)"); return }
        #expect(innerLine.contains("isn't allowed"))
    }

    // MARK: 16 — a reminder made but not recorded is adopted, not made twice

    @Test func aReminderWhoseRecordWriteFailedIsNotMadeAgain() async {
        let backend = FakeRemindersBackend()
        var settings = AfterMeetingSettings()
        settings.remindersEnabled = true
        settings.remindersEveryone = true
        let meeting = AfterMeetingFixture.meeting()
        struct DiskFull: Error {}
        let first = await AfterMeetingReminders.sync(meeting: meeting, settings: settings, userName: "", existing: [],
                                                     backend: backend, made: { _ in throw DiskFull() })
        guard case .transient = first else { Issue.record("\(first)"); return }
        #expect(backend.created.count == 1)

        let links = LinkBox()
        let second = await AfterMeetingReminders.sync(meeting: meeting, settings: settings, userName: "", existing: [],
                                                      backend: backend, made: { links.append($0) })
        guard case .done(let detail) = second else { Issue.record("\(second)"); return }
        #expect(detail?.contains("1 already there") == true)
        let expected = AfterMeetingReminders.items(in: meeting.summary, userNames: [], everyone: true).count
        #expect(backend.created.count == expected)                   // the first one was not made twice
        #expect(links.all.count == expected)
        #expect(links.all.first?.reminderId == "reminder-1")
    }

    final class LinkBox: @unchecked Sendable {
        private let lock = NSLock()
        private var links: [ReminderLink] = []
        func append(_ link: ReminderLink) { lock.withLock { links.append(link) } }
        var all: [ReminderLink] { lock.withLock { links } }
    }

    // MARK: 17 — a hung note write or Reminders call is given up on

    @Test func aHungWriteIsGivenUpAndTriedAgain() async throws {
        // Work that blocks its thread until the test lets it go (a hung file
        // system): given up on long before, even on a busy test run.
        let hung = DispatchSemaphore(value: 0)
        defer { hung.signal() }
        let started = Date()
        await #expect(throws: KleothTimeoutError.self) {
            _ = try await AfterMeetingEngine.offThread(seconds: 0.2) { _ = hung.wait(timeout: .now() + 30); return 1 }
        }
        #expect(Date().timeIntervalSince(started) < 10)

        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        var settings = AfterMeetingSettings()
        settings.remindersEnabled = true
        var engine = engine(settings, clock: Clock(), reminders: HungRemindersBackend())
        engine.remindersDeadline = 0.2
        try engine.begin(.reminders, in: dir, trigger: .automatic)
        let entry = await engine.attempt(.reminders, in: dir)
        #expect(entry?.state == .pending)
        #expect(entry?.lastError?.contains("didn't answer") == true)
    }

    final class HungRemindersBackend: RemindersBackend, @unchecked Sendable {
        func hasAccess() async -> Bool {
            try? await Task.sleep(for: .seconds(30))
            return true
        }
        func resolveList(identifier: String?, defaultTitle: String) async throws -> (id: String, title: String) { ("l", "L") }
        func create(_ draft: ReminderDraft, inList listId: String) async throws -> String { "r" }
        func remindersMade(inList listId: String, link: String) async -> [String: String] { [:] }
    }

    // MARK: 19 — a note that can't be read yet is waited for, never doubled

    @Test func aNoteThatCannotBeReadYetIsTriedAgain() throws {
        let vault = try AfterMeetingFixture.temporaryFolder("vault")
        defer { try? FileManager.default.removeItem(at: vault) }
        var settings = AfterMeetingSettings()
        settings.notesFolder = vault.path
        let meeting = AfterMeetingFixture.meeting()
        let first = AfterMeetingNote.write(meeting, settings: settings, previousFile: nil, previousHash: nil)
        let name = try #require(first.noteFile)
        let note = vault.appendingPathComponent(name)

        // Present but unreadable (a lock, a placeholder that won't open).
        chmod(note.path, 0o000)
        let locked = AfterMeetingNote.write(meeting, settings: settings, previousFile: name, previousHash: first.noteHash)
        chmod(note.path, 0o644)
        guard case .transient(let line, _) = locked.outcome else { Issue.record("\(locked.outcome)"); return }
        #expect(line.contains("Couldn't read"))

        // Evicted by iCloud: only its stand-in is there.
        try FileManager.default.moveItem(at: note, to: vault.appendingPathComponent(".\(name).icloud"))
        let evicted = AfterMeetingNote.write(meeting, settings: settings, previousFile: name, previousHash: first.noteHash)
        guard case .transient = evicted.outcome else { Issue.record("\(evicted.outcome)"); return }
        let names = try FileManager.default.contentsOfDirectory(atPath: vault.path)
        #expect(names == [".\(name).icloud"], "\(names)")
    }
}
