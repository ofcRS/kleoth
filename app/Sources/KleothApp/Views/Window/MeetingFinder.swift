import Foundation
import KleothCore
import os

/// The window's search in the words of all meetings: the same index as `kleoth search` and the MCP server, on one thread of its
/// own. While the folders are read for the first time a search waits for minutes: in the app's shared threads every typed
/// letter would hold one. Its cache lives in `~/Library/Caches` (a demo launch keeps its own in the temporary folder).
///
/// What is looked for is never logged.
@MainActor final class MeetingFinder: ObservableObject {
    static let shared = MeetingFinder()

    /// Meetings are read into the index: the first time, or many new ones.
    @Published private(set) var isReading = false
    /// Only for the `find` script: an answer is held back, and the first reading is shown.
    var holdsAnswers = false
    var showsReading = false { didSet { isReading = showsReading } }

    private let queue = DispatchQueue(label: "dev.kleoth.find", qos: .userInitiated)
    private var indexes: [String: MeetingSearchIndex] = [:]

    private init() {}

    /// Nil when the calling task was cancelled: other words were typed.
    func search(_ words: String, groups: [MeetingSearchOptions], in root: URL) async -> MeetingSearchGroups? {
        let index = index(for: root), stop = StopFlag(), progress = reports()
        let found = await withTaskCancellationHandler {
            await withCheckedContinuation { (answer: CheckedContinuation<MeetingSearchGroups?, Never>) in
                queue.async {
                    // Typed over while it waited.
                    guard !stop.isSet else { return answer.resume(returning: nil) }
                    answer.resume(returning: index.search(words, groups: groups, progress: progress, shouldStop: { stop.isSet }))
                }
            }
        } onCancel: {
            stop.set()
        }
        done()
        while holdsAnswers { try? await Task.sleep(for: .milliseconds(20)) }
        return Task.isCancelled ? nil : found
    }

    /// Brings the cache up to date when the window opens, so the first search doesn't wait for it.
    func warm(_ root: URL) {
        let index = index(for: root), progress = reports()
        queue.async { [weak self] in
            index.refresh(progress: progress)
            Task { @MainActor in self?.done() }
        }
    }

    /// Takes a meeting's words out of the cache now: it went to the Trash.
    func forget(_ dir: URL) {
        let index = index(for: dir.deletingLastPathComponent()), folder = dir.lastPathComponent
        queue.async { index.forget(folder: folder) }
    }

    private func reports() -> @Sendable (Int, Int) -> Void {
        { [weak self] done, total in
            // One or two changed meetings are read before anybody sees it.
            guard total > 5, done < total else { return }
            Task { @MainActor in if let self, !self.isReading { self.isReading = true } }
        }
    }

    private func done() { if isReading, !showsReading { isReading = false } }

    /// One for each folder, kept: it remembers which folders are no meetings.
    private func index(for root: URL) -> MeetingSearchIndex {
        if let index = indexes[root.path] { return index }
        let cache: URL? = DemoMode.isOn
            ? FileManager.default.temporaryDirectory.appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "kleoth-demo").search", isDirectory: true)
            : nil
        let index = MeetingSearchIndex(library: MeetingLibrary(root: root), cacheDirectory: cache)
        indexes[root.path] = index
        return index
    }
}

/// Set once from any thread.
private final class StopFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}
