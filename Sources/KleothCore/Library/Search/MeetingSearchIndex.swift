import CryptoKit
import Foundation

/// Full-text search over a meeting library, on this Mac, with no service and
/// no database (meetings-MCP design §4): one small cache file per meeting in
/// `~/Library/Caches`, rebuilt when the meeting's files change, scanned on
/// every query.
///
/// Thread-safe: refreshes are serialized; searches read files only.
public final class MeetingSearchIndex: @unchecked Sendable {
    public let library: MeetingLibrary
    public let cacheDirectory: URL
    private let refreshLock = NSLock()

    /// Folder names checked and found not to be meetings, with the stamp they were checked at.
    private var notMeetings: [String: String] = [:]

    public init(library: MeetingLibrary, cacheDirectory: URL? = nil) {
        self.library = library
        self.cacheDirectory = cacheDirectory ?? Self.defaultCacheDirectory(for: library.root)
    }

    /// `~/Library/Caches/dev.kleoth.app/search-v1/<hash of the library path>`:
    /// one cache per meetings folder; deleting it loses nothing.
    public static func defaultCacheDirectory(for root: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let path = root.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return caches
            .appendingPathComponent("dev.kleoth.app", isDirectory: true)
            .appendingPathComponent("search-v1", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    /// What a refresh found and did.
    public struct RefreshReport: Sendable, Equatable {
        /// Meetings in the cache after the refresh.
        public var meetings: Int
        /// Cache files written now (new or changed meetings).
        public var rebuilt: Int
        /// Cache files removed (meetings gone).
        public var removed: Int
        public var seconds: Double
    }

    /// Brings every cache file up to date with the library and returns the
    /// entries. A meeting is rebuilt when any of its four source files changed
    /// size or modification time, when the cache file is unreadable, or when
    /// macOS changed (its base forms may have). `progress` gets (done, total)
    /// for the meetings being rebuilt, from worker threads.
    @discardableResult
    public func refresh(progress: (@Sendable (Int, Int) -> Void)? = nil) -> RefreshReport {
        refreshEntries(progress: progress).report
    }

    func refreshEntries(progress: (@Sendable (Int, Int) -> Void)? = nil) -> (entries: [SearchEntry], report: RefreshReport) {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        let began = Date()
        let fm = FileManager.default
        let os = ProcessInfo.processInfo.operatingSystemVersionString

        let folders = (try? fm.contentsOfDirectory(
            at: library.root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        var entries: [SearchEntry] = []
        var stale: [(dir: URL, fingerprint: String)] = []
        var liveNames = Set<String>()
        let skipped = notMeetings
        let candidates = folders.filter { !MeetingLibrary.reservedFolderNames.contains($0.lastPathComponent) }
        let loaded = Parallel.map(candidates) { dir -> CacheLookup in
            let name = dir.lastPathComponent
            guard let fingerprint = Self.fingerprint(of: dir) else { return .skip }
            if skipped[name] == fingerprint { return .skip }
            if let data = try? Data(contentsOf: self.cacheFile(for: name), options: .alwaysMapped),
               let entry = SearchEntry(folder: name, data: data),
               entry.header.fingerprint == fingerprint, entry.header.os == os {
                return .fresh(entry)
            }
            return .stale(fingerprint)
        }
        for (dir, lookup) in zip(candidates, loaded) {
            switch lookup {
            case .fresh(let entry):
                entries.append(entry)
                liveNames.insert(dir.lastPathComponent)
            case .stale(let fingerprint):
                stale.append((dir, fingerprint))
            case .skip:
                break
            }
        }

        // Rebuild what changed, on every core.
        let work = BuildWork(items: stale)
        if !stale.isEmpty {
            // Made only when there is something to write: a folder with no meetings leaves no trace.
            try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let total = stale.count
            let workers = max(1, min(total, ProcessInfo.processInfo.activeProcessorCount))
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                let lemmatizer = Lemmatizer()
                while let (index, item) = work.next() {
                    let result = build(dir: item.dir, fingerprint: item.fingerprint, os: os, lemmatizer: lemmatizer)
                    let done = work.finish(index, result)
                    progress?(done, total)
                }
            }
        }
        var rebuilt = 0
        for (index, item) in stale.enumerated() {
            let name = item.dir.lastPathComponent
            switch work.results[index] {
            case .entry(let entry):
                entries.append(entry)
                liveNames.insert(name)
                rebuilt += 1
            case .notAMeeting:
                notMeetings[name] = item.fingerprint
            case .none:
                break
            }
        }

        // Cache files of meetings that are gone.
        var removed = 0
        let cached = (try? fm.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []
        for file in cached where file.hasSuffix(".idx") {
            let name = String(file.dropLast(4))
            if !liveNames.contains(name) {
                try? fm.removeItem(at: cacheDirectory.appendingPathComponent(file))
                removed += 1
            }
        }
        let report = RefreshReport(
            meetings: entries.count, rebuilt: rebuilt, removed: removed, seconds: Date().timeIntervalSince(began))
        return (entries, report)
    }

    private func cacheFile(for folder: String) -> URL {
        cacheDirectory.appendingPathComponent(folder + ".idx")
    }

    /// Builds and writes one meeting's cache file.
    private func build(dir: URL, fingerprint: String, os: String, lemmatizer: Lemmatizer) -> BuildResult {
        guard let listing = library.listing(at: dir) else { return .notAMeeting }
        let summary = library.summary(for: listing).summary
        let transcript = library.transcript(for: listing).transcript
        let rows = SearchEntryBuilder.rows(listing: listing, summary: summary, transcript: transcript)
        let header = SearchEntryHeader(
            fingerprint: fingerprint, os: os, title: listing.title, date: listing.date,
            started: listing.startedAt?.timeIntervalSince1970, people: listing.people, tokens: 0, rows: 0, formBytes: 0)
        let data = SearchEntryBuilder.encode(header: header, rows: rows, lemmatizer: lemmatizer)
        try? data.write(to: cacheFile(for: listing.id), options: .atomic)
        guard let entry = SearchEntry(folder: listing.id, data: data) else { return .notAMeeting }
        return .entry(entry)
    }

    /// Size and modification time of the four files a meeting's search entry
    /// is made from (`-` for a missing one), or nil for a non-folder.
    static func fingerprint(of dir: URL) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return ["meta.json", "summary.json", "transcript.json", "speakers.json"].map { name -> String in
            var info = stat()
            guard stat(dir.appendingPathComponent(name).path, &info) == 0 else { return "-" }
            return "\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        }.joined(separator: "|")
    }
}

private enum CacheLookup: Sendable {
    case fresh(SearchEntry)
    case stale(String)
    case skip
}

private enum BuildResult {
    case entry(SearchEntry)
    case notAMeeting
}

/// The shared queue of meetings to rebuild.
private final class BuildWork: @unchecked Sendable {
    let items: [(dir: URL, fingerprint: String)]
    private(set) var results: [BuildResult?]
    private var nextIndex = 0
    private var doneCount = 0
    private let lock = NSLock()

    init(items: [(dir: URL, fingerprint: String)]) {
        self.items = items
        self.results = Array(repeating: nil, count: items.count)
    }

    func next() -> (Int, (dir: URL, fingerprint: String))? {
        lock.lock()
        defer { lock.unlock() }
        guard nextIndex < items.count else { return nil }
        defer { nextIndex += 1 }
        return (nextIndex, items[nextIndex])
    }

    /// Records a result; returns how many are done.
    func finish(_ index: Int, _ result: BuildResult) -> Int {
        lock.lock()
        defer { lock.unlock() }
        results[index] = result
        doneCount += 1
        return doneCount
    }
}
