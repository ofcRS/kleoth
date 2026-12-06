import Foundation

/// What a finished child process left behind.
public struct ProcessResult: Sendable, Equatable {
    public let stdout: Data
    public let stderr: Data
    public let status: Int32

    public init(stdout: Data, stderr: Data, status: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.status = status
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

/// The seam the CLI adapters spawn through. `FoundationProcessRunner` in the
/// app and probes; a recording mock in tests.
public protocol ProcessRunner: Sendable {
    /// Runs `executable` to completion. `stdin` is written (off the caller's
    /// thread — a large payload to a child that never reads it must not
    /// block past the deadline) then closed. Throws `ProviderError.timedOut`
    /// after `timeout` seconds (the process is terminated), and
    /// `CancellationError` when the calling task is cancelled (likewise
    /// terminated). A non-zero exit is NOT an error here — the adapter
    /// decides what the output means. `run` always returns (or throws) — it
    /// never blocks forever, even if a grandchild the caller spawned
    /// inherits the pipes and never lets them see EOF.
    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessResult

    /// ``run(executable:arguments:stdin:environment:timeout:)`` in
    /// `currentDirectory` (nil = this process's own). The default ignores the
    /// directory, so a test double needs nothing new; `FoundationProcessRunner`
    /// honours it (the after-meeting command runs in the meeting folder).
    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        environment: [String: String],
        timeout: TimeInterval,
        currentDirectory: URL?
    ) async throws -> ProcessResult
}

public extension ProcessRunner {
    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        environment: [String: String],
        timeout: TimeInterval,
        currentDirectory: URL?
    ) async throws -> ProcessResult {
        try await run(executable: executable, arguments: arguments, stdin: stdin, environment: environment, timeout: timeout)
    }
}

/// `Foundation.Process` behind ``ProcessRunner``. Both pipes are drained by
/// `readabilityHandler` callbacks — Foundation's own background queue, never
/// a blocking read on the Swift Concurrency cooperative pool (blocking that
/// pool can starve the very timeout task that is supposed to bound this call)
/// — and termination is awaited through the process's own `terminationHandler`.
public struct FoundationProcessRunner: ProcessRunner {
    /// After the child exits (or is terminated), how long to keep waiting for
    /// EOF on the pipes before returning whatever has been read so far. A
    /// grandchild with inherited stdio (what `claude`/`codex` may spawn) can
    /// hold a pipe open long after the process we actually waited on has
    /// exited; this bounds that wait so `run` always returns.
    private static let outputGracePeriod: TimeInterval = 1.0

    /// The most bytes kept per pipe: the TAIL (the pipes are still drained to
    /// the end). Nil keeps everything (the AI adapters parse their whole output).
    public var outputLimit: Int?

    /// Where a running child's process group is listed, so a quitting app
    /// can stop it (`ProcessGroupRegistry.stopAll`). Nil: not listed.
    public var registry: ProcessGroupRegistry?

    /// Tests only: how long the timeout task waits between SIGTERM and its
    /// throw, so the child's exit reliably lands first (the race of review item 1).
    var raceWindowForTests: TimeInterval = 0

    public init(outputLimit: Int? = nil, registry: ProcessGroupRegistry? = nil) {
        self.outputLimit = outputLimit
        self.registry = registry
    }

    public func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessResult {
        try await run(executable: executable, arguments: arguments, stdin: stdin, environment: environment,
                      timeout: timeout, currentDirectory: nil)
    }

    public func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        environment: [String: String],
        timeout: TimeInterval,
        currentDirectory: URL?
    ) async throws -> ProcessResult {
        let box = ProcessBox(executable: executable, arguments: arguments, environment: environment,
                             currentDirectory: currentDirectory, outputLimit: outputLimit)
        if registry?.isStopping == true { throw CancellationError() }
        try box.start(stdin: stdin)
        registry?.add(box)
        // Covers every exit below — success, `ProviderError.timedOut`, and a
        // cancellation throw alike — so a pending EOF that `collect` never
        // gets called to consume can't leave an armed dispatch source behind.
        defer {
            registry?.remove(box)
            box.finish()
        }

        let status: Int32
        do {
            status = try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Int32.self) { group in
                    group.addTask { await box.waitForExit() }
                    let raceWindow = raceWindowForTests
                    group.addTask {
                        try await Task.sleep(for: .seconds(timeout))
                        // Marked BEFORE the signal: an exit the signal caused
                        // can win the race below, and must still read as a timeout.
                        box.markTimedOut()
                        box.terminate()
                        if raceWindow > 0 { usleep(useconds_t(raceWindow * 1_000_000)) }    // a preempted thread, on purpose
                        throw ProviderError.timedOut
                    }
                    // Exactly two tasks were just added, so the first result is
                    // never nil — either the exit status, or the timeout task's
                    // thrown error (which also terminated the process).
                    let first = try await group.next()!
                    group.cancelAll()
                    return first
                }
            } onCancel: {
                box.terminate()
            }
        } catch {
            if box.didTimeOut { throw ProviderError.timedOut }
            throw error
        }
        // Whoever won the race: a run the timeout stopped is a timeout (not
        // "exit 15"), and one an app quit stopped is a cancellation.
        if box.didTimeOut { throw ProviderError.timedOut }
        if registry?.isStopping == true { throw CancellationError() }
        try Task.checkCancellation()
        // Collected in parallel, each bounded by its own grace period — a
        // slow/held-open stderr must not add to stdout's wait.
        async let stdoutData = box.stdout(within: Self.outputGracePeriod)
        async let stderrData = box.stderr(within: Self.outputGracePeriod)
        return ProcessResult(stdout: await stdoutData, stderr: await stderrData, status: status)
    }
}

/// Owns the `Process`, its three pipes, and the two output collectors.
/// `@unchecked Sendable`: `process`/the pipes are configured once in `init`
/// and thereafter only driven through Foundation's own thread-safe `Process`
/// API (`run`, `terminate`, `terminationHandler`, `isRunning`); the mutable
/// exit-resume flag is behind `exitLock`, and each `PipeCollector` guards its
/// own buffer (and its own handler-teardown state) with its own lock.
/// `start(stdin:)` must be called exactly once, before any other method — it
/// is the only place that spawns the process — and `finish()` must be called
/// on every exit path of the caller that started it, even one that never
/// reads output, so the pipe readers are always torn down deterministically.
final class ProcessBox: @unchecked Sendable {
    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let stdinPipe = Pipe()
    private let stdoutCollector: PipeCollector
    private let stderrCollector: PipeCollector
    private let exitLock = NSLock()
    private var resumed = false
    private var timedOut = false
    /// The child's own process group (Foundation's `Process` starts every
    /// child as the leader of a new group: probed on macOS 26), so a signal
    /// reaches what the child started too. Nil when it is not its own group:
    /// then only the child is signalled, never this process's group.
    private var group: pid_t?

    init(executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL? = nil,
         outputLimit: Int? = nil) {
        stdoutCollector = PipeCollector(limit: outputLimit)
        stderrCollector = PipeCollector(limit: outputLimit)
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe
    }

    func markTimedOut() { exitLock.withLock { timedOut = true } }
    var didTimeOut: Bool { exitLock.withLock { timedOut } }

    func start(stdin: Data?) throws {
        stdoutCollector.start(handle: stdoutPipe.fileHandleForReading)
        stderrCollector.start(handle: stderrPipe.fileHandleForReading)

        try process.run()
        let pid = process.processIdentifier
        if pid > 0, getpgid(pid) == pid, pid != getpgrp() {
            exitLock.withLock { group = pid }
        }

        let inHandle = stdinPipe.fileHandleForWriting
        // A child that exits before reading all of stdin (e.g. an
        // unauthenticated `claude -p` that fails in milliseconds) delivers
        // SIGPIPE on write, which by default kills THIS process, not just the
        // write call — `try?` is no protection, the signal fires inside
        // write(2) before it can return an error. Disable SIGPIPE delivery on
        // the write end instead, so a failed write throws EPIPE like a normal
        // error.
        _ = fcntl(inHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard let stdin, !stdin.isEmpty else {
            try? inHandle.close()
            return
        }
        // Off the caller's (cooperative-pool) thread, and not awaited: a
        // payload bigger than the pipe's buffer (64 KiB) to a child that
        // never reads stdin would otherwise block here past the deadline —
        // the timeout task below only starts once `start` returns. Once
        // `terminate()` kills the child, the read end closes and this write
        // unblocks with EPIPE (SIGPIPE already disabled above), so the GCD
        // thread is released rather than leaked.
        let payload = stdin
        DispatchQueue.global().async {
            do {
                try inHandle.write(contentsOf: payload)
            } catch {
                // Expected when the child already exited, stopped reading, or
                // was terminated mid-write — not a failure of `run` itself.
            }
            try? inHandle.close()
        }
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            if !process.isRunning {
                resumeOnce(continuation, process.terminationStatus)
                return
            }
            process.terminationHandler = { finished in
                self.resumeOnce(continuation, finished.terminationStatus)
            }
            // The handler is installed after `run()`; if the process exited in
            // between, the handler never fires — re-check.
            if !process.isRunning {
                process.terminationHandler = nil
                resumeOnce(continuation, process.terminationStatus)
            }
        }
    }

    private func resumeOnce(_ continuation: CheckedContinuation<Int32, Never>, _ status: Int32) {
        exitLock.lock()
        defer { exitLock.unlock() }
        guard !resumed else { return }
        resumed = true
        continuation.resume(returning: status)
    }

    func terminate() {
        let group = exitLock.withLock { self.group }
        if let group {
            // The whole group: a script's own children (and theirs) too.
            guard killpg(group, SIGTERM) == 0 || process.isRunning else { return }
        } else {
            guard process.isRunning else { return }
            process.terminate()
        }
        // SIGTERM is polite; whatever ignores it gets SIGKILL two seconds
        // later — the group's members even after its leader has exited (a
        // grandchild that ignores SIGTERM). Without a group, re-read
        // `isRunning` at fire time rather than trusting a pid captured now.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if let group {
                killpg(group, SIGKILL)
            } else if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// For an app that is quitting: SIGTERM to the group now, SIGKILL to
    /// whatever is left after `grace` seconds, synchronously.
    func stopNow(grace: TimeInterval) {
        let group = exitLock.withLock { self.group }
        let target = group ?? process.processIdentifier
        guard target > 0 else { return }
        func signal(_ sig: Int32) -> Bool {
            group != nil ? killpg(target, sig) == 0 : (process.isRunning && kill(target, sig) == 0)
        }
        guard signal(SIGTERM) else { return }
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline {
            usleep(20_000)
            if !signal(0) { return }
        }
        _ = signal(SIGKILL)
    }

    func stdout(within grace: TimeInterval) async -> Data { await stdoutCollector.collect(within: grace) }
    func stderr(within grace: TimeInterval) async -> Data { await stderrCollector.collect(within: grace) }

    /// Deterministically disarms both pipe readers, whether or not `collect`
    /// was ever called on them (e.g. a timed-out or cancelled `run` never
    /// calls `stdout`/`stderr`). Idempotent — safe to call after `collect`
    /// already finished a collector, and safe to call more than once.
    func finish() {
        stdoutCollector.finish()
        stderrCollector.finish()
    }
}

/// Drains one pipe's read end via `readabilityHandler` — a callback on
/// Foundation's own queue, never a blocking read on our task's thread — into
/// a lock-protected buffer. `collect(within:)` returns that buffer once EOF
/// is seen or a grace period elapses, whichever comes first: a grandchild
/// holding the write end open past the grace period just means collection
/// stops waiting, it never blocks the caller indefinitely.
///
/// Handler teardown is deterministic, not merely "eventually true": a
/// dispatch read source re-arms after every callback, so a pending EOF that
/// is never drained and disarmed fires the handler in a tight, CPU-spinning
/// loop. `finish()` is therefore reachable from three independent places —
/// EOF itself, `ProcessBox.finish()` (covering exits that never call
/// `collect` at all), and `deinit` — and the handler closure itself clears
/// and drains even when its `weak self` has already gone (the collector can
/// be released before EOF lands: the whole `ProcessBox` is torn down by a
/// `defer` on every exit path of `FoundationProcessRunner.run`).
private final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var isFinished = false
    private var eofWaiters: [() -> Void] = []
    private weak var handle: FileHandle?
    /// Bytes kept (the tail); nil keeps everything. The pipe is drained to
    /// its end either way, or a chatty child would block on a full pipe.
    private let limit: Int?

    init(limit: Int? = nil) {
        self.limit = limit.map { max($0, 1) }
    }

    /// Appends under the lock, trimming to the tail when the buffer is past
    /// twice the limit (amortised: not a copy per chunk).
    private func append(_ chunk: Data) {
        lock.withLock {
            buffer.append(chunk)
            if let limit, buffer.count > 2 * limit {
                buffer = Data(buffer.suffix(limit))
            }
        }
    }

    func start(handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] fileHandle in
            // Drain unconditionally, before touching `self` — a `nil` self
            // must not skip clearing the handler, or this dispatch source
            // re-arms and fires again immediately with nothing to consume it.
            let chunk = fileHandle.availableData
            guard let self else {
                fileHandle.readabilityHandler = nil
                return
            }
            if chunk.isEmpty {
                self.finish()
            } else {
                self.append(chunk)
            }
        }
    }

    /// Clears the handler and marks the collector finished. Idempotent and
    /// safe from any thread/queue; the first caller wins and wakes anyone
    /// waiting in `collect`.
    func finish() {
        let (wasAlreadyFinished, waiters): (Bool, [() -> Void]) = lock.withLock {
            let already = isFinished
            isFinished = true
            let pending = already ? [] : eofWaiters
            eofWaiters.removeAll()
            return (already, pending)
        }
        handle?.readabilityHandler = nil
        if !wasAlreadyFinished {
            waiters.forEach { $0() }
        }
    }

    func collect(within grace: TimeInterval) async -> Data {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeOnce = ResumeVoidOnce(continuation)
            let alreadyFinished = lock.withLock { isFinished }
            if alreadyFinished {
                resumeOnce.fire()
                return
            }
            lock.withLock { eofWaiters.append { resumeOnce.fire() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
                // The grace period is up: stop waiting AND disarm — a
                // grandchild may hold the pipe open for a long time still.
                self?.finish()
                resumeOnce.fire()
            }
        }
        return lock.withLock {
            guard let limit, buffer.count > limit else { return buffer }
            return Data(buffer.suffix(limit))
        }
    }

    deinit {
        handle?.readabilityHandler = nil
    }
}

/// The children of one kind of run that are running now (the after-meeting
/// command's: `AfterMeetingCommand.running`), so an app that quits can stop
/// them and their process groups instead of leaving them behind with
/// ppid 1. Once ``stopAll(grace:)`` has run, every run listed here, running
/// or about to start, ends in `CancellationError`.
public final class ProcessGroupRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var boxes: [ObjectIdentifier: ProcessBox] = [:]
    private var stopping = false

    public init() {}

    var isStopping: Bool { lock.withLock { stopping } }

    /// How many runs are listed.
    public var count: Int { lock.withLock { boxes.count } }

    func add(_ box: ProcessBox) { lock.withLock { boxes[ObjectIdentifier(box)] = box } }
    func remove(_ box: ProcessBox) { _ = lock.withLock { boxes.removeValue(forKey: ObjectIdentifier(box)) } }

    /// SIGTERM to every listed process group, then SIGKILL to whatever is
    /// left after `grace` seconds. Synchronous: for `applicationWillTerminate`.
    public func stopAll(grace: TimeInterval = 0.5) {
        let running = lock.withLock {
            stopping = true
            return Array(boxes.values)
        }
        for box in running { box.stopNow(grace: grace) }
    }
}

/// Resumes a `Void` continuation exactly once, whichever caller — EOF or the
/// grace-period timer — gets there first. The loser's callback becomes a
/// harmless no-op.
private final class ResumeVoidOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private let continuation: CheckedContinuation<Void, Never>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func fire() {
        let shouldResume = lock.withLock {
            guard !fired else { return false }
            fired = true
            return true
        }
        if shouldResume { continuation.resume() }
    }
}
