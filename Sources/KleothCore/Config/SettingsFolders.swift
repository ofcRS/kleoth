import Foundation

// Where a meeting goes while the settings can't be read, and how it comes
// home once they can (design `docs/plans/2026-12-09-settings-unavailable.md`
// §9, review item 1).

/// The meetings folder to use while the settings can't be read and no read
/// has ever recorded one (the first 0.8.1 launch is the update's prompting
/// launch): the folder earlier versions left their marks in.
public enum SettingsFolderFallback {
    /// The one existing folder every source names, or nil when they name
    /// none or more than one (no guessing: then config.json's or the default
    /// folder is used, and the meeting is moved home after the read).
    /// - `audioRepairFolders`: the keys of `dev.kleoth.meetingAudioRepair`
    ///   (one per meetings folder the app opened since 0.5.8);
    /// - `handOffEntries`: `dev.kleoth.unfinishedMeetingHandOff` (meeting
    ///   folders, `#again` suffixed or not): their parent;
    /// - `searchCacheRoots`: the search caches' `library.json` roots.
    public static func folder(
        audioRepairFolders: [String],
        handOffEntries: [String],
        searchCacheRoots: [String],
        isDirectory: (String) -> Bool
    ) -> String? {
        var candidates = Set<String>()
        for folder in audioRepairFolders + searchCacheRoots {
            candidates.insert(standardized(folder))
        }
        for entry in handOffEntries {
            let meeting = UnfinishedMeeting.handOffRecordPath(entry)
            candidates.insert(standardized((meeting as NSString).deletingLastPathComponent))
        }
        let existing = candidates.filter { !$0.isEmpty && $0 != "/" && isDirectory($0) }
        return existing.count == 1 ? existing.first : nil
    }

    /// The folders named in the launch repair's state (a JSON object, folder → state).
    public static func audioRepairFolders(from data: Data?) -> [String] {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return object.keys.sorted()
    }

    /// The `root` of every search cache under `caches`
    /// (`MeetingSearchIndex.markerFileName` in each 16-hex-digit folder).
    public static func searchCacheRoots(in caches: URL) -> [String] {
        let fm = FileManager.default
        var roots: [String] = []
        for name in ((try? fm.contentsOfDirectory(atPath: caches.path)) ?? []).sorted() {
            guard name.count == 16, name.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { continue }
            let marker = caches.appendingPathComponent(name).appendingPathComponent(MeetingSearchIndex.markerFileName)
            guard let data = MeetingFiles.read(marker, maxBytes: 64 << 10),
                  let root = (try? JSONValue.parse(data))?["root"]?.stringValue else { continue }
            roots.append(root)
        }
        return roots
    }

    static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }
}

/// Bringing a meeting recorded while the settings could not be read into the
/// user's meetings folder, once they can: moved, never copied, never over
/// anything.
public enum SettingsRelocation {
    public enum Plan: Equatable, Sendable {
        /// The folder is gone: nothing to do.
        case gone
        /// Already in the meetings folder.
        case home
        /// Still recording or being saved: later.
        case wait
        /// Move it here.
        case move(to: String)
    }

    public enum Outcome: Equatable, Sendable {
        case moved(to: String)
        /// A folder of that name is already there: both stay as they are.
        case nameTaken(String)
        /// The meetings folder is on another volume: a rename can't move it.
        case otherVolume
        case failed(errno: Int32)
    }

    /// `busy`: standardized paths of folders being recorded or saved.
    public static func plan(folder: String, home: String, busy: Set<String>, exists: (String) -> Bool) -> Plan {
        let folder = SettingsFolderFallback.standardized(folder)
        let home = SettingsFolderFallback.standardized(home)
        guard exists(folder) else { return .gone }
        if busy.contains(folder) { return .wait }
        if (folder as NSString).deletingLastPathComponent == home { return .home }
        return .move(to: (home as NSString).appendingPathComponent((folder as NSString).lastPathComponent))
    }

    /// One atomic rename that refuses to replace anything (`RENAME_EXCL`):
    /// a plain `rename(2)` would replace an empty folder of the same name.
    /// Never creates the meetings folder and never copies across volumes.
    public static func move(_ folder: String, to destination: String) -> Outcome {
        if renamex_np(folder, destination, UInt32(RENAME_EXCL)) == 0 { return .moved(to: destination) }
        return outcome(errno: errno, destination: destination)
    }

    public static func outcome(errno code: Int32, destination: String) -> Outcome {
        switch code {
        case EEXIST, ENOTEMPTY: return .nameTaken(destination)
        case EXDEV: return .otherVolume
        default: return .failed(errno: code)
        }
    }
}
