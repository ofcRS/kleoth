import CryptoKit
import Foundation

/// Full-text search over a meeting library, on this Mac, with no service and
/// no database (meetings-MCP design §4): one small cache file per meeting in
/// `~/Library/Caches`, rebuilt when the meeting's files change, scanned on
/// every query.
///
/// The cache holds every meeting's words, so it is kept like the meetings
/// themselves (design §8, §10): its folders are the user's alone (0700), a
/// meeting's file goes when the meeting does (`forget`, or the next refresh),
/// and the cache of a meetings folder no longer in use is deleted after
/// `unusedCacheDays`.
///
/// Thread-safe: refreshes are serialized; searches read files only.
public final class MeetingSearchIndex: @unchecked Sendable {
    public let library: MeetingLibrary
    public let cacheDirectory: URL
    private let refreshLock = NSLock()

    /// Folder names checked and found not to be meetings, with the stamp they were checked at.
    private var notMeetings: [String: String] = [:]
    /// Whether this index has looked for other folders' caches to delete.
    private var prunedOthers = false

    /// Names which meetings folder a cache belongs to, and when it was last used (its date).
    public static let markerFileName = "library.json"
    /// A cache unused this long, or whose meetings folder is gone, is deleted.
    public static let unusedCacheDays = 14.0
    static let cacheParentName = "search-v1"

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
            .appendingPathComponent(cacheParentName, isDirectory: true)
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
        /// Stopped by `shouldStop` before it was done (what was written stays valid).
        public var stopped = false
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

    /// Deletes one meeting's cache file now (the app calls it when a meeting
    /// goes to the Trash). `folder` is a folder name, never a path.
    public func forget(folder: String) {
        guard !folder.isEmpty, !folder.contains("/"), folder != ".", folder != ".." else { return }
        refreshLock.lock()
        defer { refreshLock.unlock() }
        try? FileManager.default.removeItem(at: cacheFile(for: folder))
    }

    func refreshEntries(
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) -> (entries: [SearchEntry], report: RefreshReport) {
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
        if !stale.isEmpty, !shouldStop() {
            // Made only when there is something to write: a folder with no meetings leaves no trace.
            Self.makePrivateDirectory(cacheDirectory)
            let total = stale.count
            let workers = max(1, min(total, ProcessInfo.processInfo.activeProcessorCount))
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                let lemmatizer = Lemmatizer()
                while !shouldStop(), let (index, item) = work.next() {
                    // NaturalLanguage and Foundation hand back autoreleased objects; this thread's
                    // pool would otherwise drain only when the whole rebuild ends (1.4 GB at 1,000).
                    let result = autoreleasepool {
                        build(dir: item.dir, fingerprint: item.fingerprint, os: os, lemmatizer: lemmatizer)
                    }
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
                // Not reached (stopped): its old cache file, if any, stays for next time.
                liveNames.insert(name)
            }
        }
        let stopped = shouldStop() || work.results.contains { $0 == nil }

        // Cache files of meetings that are gone.
        var removed = 0
        if !stopped {
            let cached = (try? fm.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []
            for file in cached where file.hasSuffix(".idx") {
                let name = String(file.dropLast(4))
                if !liveNames.contains(name) {
                    try? fm.removeItem(at: cacheDirectory.appendingPathComponent(file))
                    removed += 1
                }
            }
            markInUse()
            pruneOtherCachesOnce()
        }
        let report = RefreshReport(
            meetings: entries.count, rebuilt: rebuilt, removed: removed,
            seconds: Date().timeIntervalSince(began), stopped: stopped)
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
        // A link (to a folder or a file) is never read, so it reads as absent here too.
        guard MeetingFiles.directoryModified(dir) != nil else { return nil }
        return ["meta.json", "summary.json", "transcript.json", "speakers.json"].map { name -> String in
            MeetingFiles.regularFile(dir.appendingPathComponent(name))?.stamp ?? "-"
        }.joined(separator: "|")
    }

    // MARK: Keeping the cache tidy

    /// Creates `dir` (and, in the standard layout, `search-v1`) readable by
    /// this user only, and narrows one made before that.
    static func makePrivateDirectory(_ dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let parent = dir.deletingLastPathComponent()
        if parent.lastPathComponent == cacheParentName { chmod(parent.path, 0o700) }
    }

    /// Writes (at most hourly) which meetings folder this cache is for: its
    /// date is when the cache was last used, for `pruneOtherCaches`.
    private func markInUse() {
        let marker = cacheDirectory.appendingPathComponent(Self.markerFileName)
        guard MeetingFiles.directoryModified(cacheDirectory) != nil else { return }
        if let info = MeetingFiles.regularFile(marker), Date().timeIntervalSince1970 - Double(info.modified.tv_sec) < 3_600 {
            return
        }
        let body = JSONValue.object(["root": .string(library.root.path)])
        try? body.compactData().write(to: marker, options: .atomic)
    }

    /// Once per index, in the standard layout: delete the caches of other
    /// meetings folders that are gone or unused.
    private func pruneOtherCachesOnce() {
        guard !prunedOthers else { return }
        prunedOthers = true
        let parent = cacheDirectory.deletingLastPathComponent()
        guard parent.lastPathComponent == Self.cacheParentName else { return }
        Self.pruneOtherCaches(in: parent, keeping: cacheDirectory)
    }

    /// Deletes, under `caches`, every other folder's cache (a 16-hex-digit
    /// folder) whose meetings folder no longer exists, or that has not been
    /// used for `maxAge` (its marker's date; a cache without one, its own
    /// date). Returns how many went. Nothing else under `caches` is touched.
    @discardableResult
    public static func pruneOtherCaches(
        in caches: URL, keeping: URL, now: Date = Date(), maxAge: TimeInterval = unusedCacheDays * 86_400
    ) -> Int {
        let fm = FileManager.default
        let keep = keeping.standardizedFileURL.path
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: caches.path)) ?? [] {
            guard name.count == 16, name.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { continue }
            let dir = caches.appendingPathComponent(name, isDirectory: true)
            guard dir.standardizedFileURL.path != keep, let folderDate = MeetingFiles.directoryModified(dir) else { continue }
            let marker = dir.appendingPathComponent(markerFileName)
            var lastUsed = folderDate
            var rootGone = false
            if let info = MeetingFiles.regularFile(marker),
               let data = MeetingFiles.read(marker, maxBytes: 64 << 10),
               let root = (try? JSONValue.parse(data))?["root"]?.stringValue {
                lastUsed = Date(timeIntervalSince1970: Double(info.modified.tv_sec))
                var isDirectory: ObjCBool = false
                rootGone = !fm.fileExists(atPath: root, isDirectory: &isDirectory) || !isDirectory.boolValue
            }
            if rootGone || now.timeIntervalSince(lastUsed) > maxAge {
                if (try? fm.removeItem(at: dir)) != nil { removed += 1 }
            }
        }
        return removed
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
