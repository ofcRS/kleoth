import Testing
import Foundation
@testable import KleothCore

@Suite struct TimeoutTests {
    /// Deadlines that must not fire are hang guards: 60 s, as a loaded CI
    /// runner can leave a test unscheduled for 17 s.
    @Test func returnsValueBeforeDeadline() async throws {
        let value = try await withTimeout(seconds: 60) { 42 }
        #expect(value == 42)
    }

    @Test func throwsKleothTimeoutErrorAfterDeadline() async {
        let started = Date()
        do {
            _ = try await withTimeout(seconds: 0.05) { () async throws -> Int in
                try await Task.sleep(nanoseconds: 120_000_000_000)
                return 1
            }
            Issue.record("Expected a timeout")
        } catch let error as KleothTimeoutError {
            #expect(error.seconds == 0.05)
            #expect(error.errorDescription?.contains("timed out") == true)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        // Must return promptly, not after the operation's own 120 s sleep. The
        // bound is wide on purpose: a shared CI runner took 1.25 s for a 0.05 s
        // deadline, and 6.8 s for a 0.2 s one in a loaded start of the run.
        #expect(Date().timeIntervalSince(started) < 30)
    }

    @Test func cancelsTheLosingOperation() async {
        // Actor box so the operation can report back across the task boundary.
        actor Flag {
            private(set) var cancelled = false
            func mark() { cancelled = true }
        }
        let flag = Flag()

        do {
            _ = try await withTimeout(seconds: 0.05) { () async throws -> Int in
                do {
                    try await Task.sleep(nanoseconds: 120_000_000_000)
                } catch {
                    await flag.mark()
                    throw error
                }
                return 1
            }
            Issue.record("Expected a timeout")
        } catch is KleothTimeoutError {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // Give the cancelled child a moment to unwind and record the flag
        // (30 s: a hang guard only, far under the operation's 120 s).
        let end = Date().addingTimeInterval(30)
        while await !flag.cancelled, Date() < end {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await flag.cancelled)
    }
}

@Suite struct DeadlineTests {
    /// A completion-handler bridge: cancellation cannot cut it short, which is
    /// exactly the shape `withTimeout` fails to bound.
    private func uncancellable<T: Sendable>(after seconds: TimeInterval, value: T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                continuation.resume(returning: value)
            }
        }
    }

    /// 60 s deadlines: hang guards that must not fire (see TimeoutTests).
    @Test func returnsValueBeforeDeadline() async throws {
        let value = try await withDeadline(seconds: 60) { 42 }
        #expect(value == 42)
    }

    @Test func propagatesTheOperationsError() async {
        struct Boom: Error {}
        do {
            _ = try await withDeadline(seconds: 60) { () async throws -> Int in throw Boom() }
            Issue.record("Expected the operation's error")
        } catch is Boom {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func firesWithoutWaitingForANonCancellableOperation() async {
        let started = Date()
        do {
            _ = try await withDeadline(seconds: 0.05) { [self] () async throws -> Int in
                await uncancellable(after: 120, value: 1)
            }
            Issue.record("Expected a timeout")
        } catch let error as KleothTimeoutError {
            #expect(error.seconds == 0.05)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        // The whole point: it returns on the deadline, not on the operation's 120 s
        // (wide on purpose: a shared CI runner took 1.25 s here, and 6.8 s for a
        // 0.2 s budget in a loaded start of the run).
        #expect(Date().timeIntervalSince(started) < 30)
    }

    @Test func outerCancellationEndsTheWaitPromptly() async {
        let task = Task { () async throws -> Int in
            try await withDeadline(seconds: 120) { [self] () async throws -> Int in
                await uncancellable(after: 120, value: 1)
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        task.cancel()
        let result = await task.result
        switch result {
        case .success: Issue.record("Expected a cancellation")
        case .failure(let error): #expect(error is CancellationError)
        }
        // Not the operation's 120 s (wide on purpose, for a shared CI runner).
        #expect(Date().timeIntervalSince(started) < 30)
    }
}
