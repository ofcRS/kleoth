import Foundation

/// A meeting folder's files as the library, the search cache and the MCP
/// tools read them (meetings-MCP design §8): never through a link. A file
/// counts only when it is a regular file in the folder itself, and a meeting
/// folder only when it is a real directory, so a `meta.json` that links to
/// `~/.config/kleoth/config.json` (in a meeting folder someone sent, say) can
/// never reach an AI app. The meetings folder itself may be a link.
enum MeetingFiles {
    /// Largest file read: a ten-hour Scribe transcript is about 30 MB.
    static let maxBytes = 256 << 20

    struct Info: Equatable {
        var size: Int
        var modified: timespec

        static func == (lhs: Info, rhs: Info) -> Bool {
            lhs.size == rhs.size && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }

        /// `size:seconds.nanoseconds`, for fingerprints.
        var stamp: String { "\(size):\(modified.tv_sec).\(modified.tv_nsec)" }
    }

    /// The entry at `url` itself (a link is not followed).
    private static func linkStat(_ url: URL) -> stat? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info
    }

    /// Size and modification time of a regular file (not a link, a folder or a device), else nil.
    static func regularFile(_ url: URL) -> Info? {
        guard let info = linkStat(url), (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Info(size: Int(info.st_size), modified: info.st_mtimespec)
    }

    static func isRegularFile(_ url: URL) -> Bool { regularFile(url) != nil }

    /// The modification time of a real directory (not a link to one), else nil.
    static func directoryModified(_ url: URL) -> Date? {
        guard let info = linkStat(url), (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let time = info.st_mtimespec
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }

    /// The bytes of a regular file, opened without following a link
    /// (`O_NOFOLLOW`) and without waiting on a pipe (`O_NONBLOCK`); nil for a
    /// link, anything not a regular file, or a file over `maxBytes`.
    static func read(_ url: URL, maxBytes: Int = MeetingFiles.maxBytes) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= maxBytes else { return nil }
        var data = Data(count: Int(info.st_size))
        var filled = 0
        let complete: Bool = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return true }
            while filled < raw.count {
                let count = Foundation.read(fd, base + filled, raw.count - filled)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { break } // shorter than it was a moment ago
                filled += count
            }
            return true
        }
        guard complete else { return nil }
        if filled < data.count { data.removeSubrange(filled...) }
        return data
    }
}

/// A meeting audio file's length, from the file itself (as History shows it;
/// `meta.json`'s `cost.audio_duration_secs` is Scribe's and can be doubled),
/// probed once per file version for the life of the process.
enum AudioDurations {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: (stamp: String, seconds: Double?)] = [:]

    /// Probes `urls` on every core: opening an hour's `meeting.m4a` reads its
    /// sample table, ~7 ms, so a list of 190 meetings took 1.4 s one by one.
    static func prefetch(_ urls: [URL]) {
        _ = Parallel.map(urls) { seconds(of: $0) }
    }

    static func seconds(of url: URL?) -> Double? {
        guard let url, let info = MeetingFiles.regularFile(url) else { return nil }
        let stamp = info.stamp
        lock.lock()
        if let hit = known[url.path], hit.stamp == stamp {
            lock.unlock()
            return hit.seconds
        }
        lock.unlock()
        let seconds = AudioProbe.durationSeconds(of: url).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        lock.lock()
        known[url.path] = (stamp, seconds)
        lock.unlock()
        return seconds
    }
}
