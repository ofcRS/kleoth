import Foundation
import Testing
@testable import KleothCore

// Where a meeting goes while the settings can't be read, and how it comes
// home once they can (design `docs/plans/2026-12-09-settings-unavailable.md`
// §9, review item 1).

@Suite struct SettingsFolderFallbackTests {
    private let existing: Set<String> = ["/Users/a/Meetings", "/Users/a/Other"]
    private func isDirectory(_ path: String) -> Bool { existing.contains(path) }

    /// The first 0.8.1 launch has no folder of its own yet: what 0.8.0 left
    /// names it when every source agrees on one existing folder.
    @Test func oneFolderNamedByEverySourceIsUsed() {
        let folder = SettingsFolderFallback.folder(
            audioRepairFolders: ["/Users/a/Meetings"],
            handOffEntries: ["/Users/a/Meetings/meeting-2026-12-01-100000",
                             "/Users/a/Meetings/meeting-2026-12-02-100000#again"],
            searchCacheRoots: ["/Users/a/Meetings/"],
            isDirectory: isDirectory
        )
        #expect(folder == "/Users/a/Meetings")
    }

    @Test func twoFoldersAreAmbiguous() {
        let folder = SettingsFolderFallback.folder(
            audioRepairFolders: ["/Users/a/Meetings"],
            handOffEntries: [],
            searchCacheRoots: ["/Users/a/Other"],
            isDirectory: isDirectory
        )
        #expect(folder == nil)
    }

    @Test func aFolderThatIsGoneDoesNotCount() {
        let folder = SettingsFolderFallback.folder(
            audioRepairFolders: ["/Users/a/Meetings", "/Volumes/Gone/Meetings"],
            handOffEntries: [],
            searchCacheRoots: [],
            isDirectory: isDirectory
        )
        #expect(folder == "/Users/a/Meetings")
    }

    @Test func nothingLeftIsNoFolder() {
        #expect(SettingsFolderFallback.folder(audioRepairFolders: [], handOffEntries: [], searchCacheRoots: [],
                                              isDirectory: isDirectory) == nil)
    }

    @Test func theRepairStateNamesItsFolders() {
        let data = Data(#"{"/Users/a/Meetings":{"completedPass":1,"pending":[],"failed":[]}}"#.utf8)
        #expect(SettingsFolderFallback.audioRepairFolders(from: data) == ["/Users/a/Meetings"])
        #expect(SettingsFolderFallback.audioRepairFolders(from: Data("[]".utf8)).isEmpty)
        #expect(SettingsFolderFallback.audioRepairFolders(from: nil).isEmpty)
    }

    @Test func searchCachesNameTheirRoots() throws {
        let caches = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: caches) }
        let one = caches.appendingPathComponent("0123456789abcdef", isDirectory: true)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try Data(#"{"root":"/Users/a/Meetings"}"#.utf8).write(to: one.appendingPathComponent("library.json"))
        let junk = caches.appendingPathComponent("not-a-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        #expect(SettingsFolderFallback.searchCacheRoots(in: caches) == ["/Users/a/Meetings"])
    }
}

@Suite struct SettingsRelocationTests {
    private let home = "/Users/a/Meetings"

    @Test func aMeetingElsewhereMovesHome() {
        let plan = SettingsRelocation.plan(folder: "/Users/a/Kleoth/meeting-1", home: home, busy: [],
                                           exists: { _ in true })
        #expect(plan == .move(to: "/Users/a/Meetings/meeting-1"))
    }

    @Test func aMeetingAlreadyHomeStays() {
        #expect(SettingsRelocation.plan(folder: "/Users/a/Meetings/meeting-1", home: home + "/", busy: [],
                                        exists: { _ in true }) == .home)
    }

    /// A meeting still recording (or being saved) is never moved under itself.
    @Test func aBusyMeetingWaits() {
        let folder = "/Users/a/Kleoth/meeting-1"
        #expect(SettingsRelocation.plan(folder: folder, home: home, busy: [folder], exists: { _ in true }) == .wait)
        #expect(SettingsRelocation.plan(folder: home + "/meeting-2", home: home, busy: [home + "/meeting-2"],
                                        exists: { _ in true }) == .wait)
    }

    @Test func aMeetingThatIsGoneIsDropped() {
        #expect(SettingsRelocation.plan(folder: "/Users/a/Kleoth/meeting-1", home: home, busy: [],
                                        exists: { _ in false }) == .gone)
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kleoth-relocate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func aMoveCarriesTheFolder() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fallback/meeting-1", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("m".utf8).write(to: source.appendingPathComponent("mic.m4a"))
        let destination = home.appendingPathComponent("meeting-1").path
        #expect(SettingsRelocation.move(source.path, to: destination) == .moved(to: destination))
        #expect(FileManager.default.fileExists(atPath: destination + "/mic.m4a"))
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    /// Never over anything: not a folder of the same name, not even an empty
    /// one (a plain rename(2) replaces an empty directory).
    @Test(arguments: [false, true])
    func aNameTakenLeavesBothAsTheyAre(emptyTarget: Bool) throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fallback/meeting-1", isDirectory: true)
        let target = root.appendingPathComponent("home/meeting-1", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: source.appendingPathComponent("mic.m4a"))
        if !emptyTarget { try Data("theirs".utf8).write(to: target.appendingPathComponent("mic.m4a")) }
        #expect(SettingsRelocation.move(source.path, to: target.path) == .nameTaken(target.path))
        #expect(FileManager.default.fileExists(atPath: source.path + "/mic.m4a"))
        #expect(FileManager.default.fileExists(atPath: target.path + "/mic.m4a") == !emptyTarget)
    }

    @Test func aHomeThatIsMissingIsAFailureNotACreation() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fallback/meeting-1", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent("missing/meeting-1").path
        #expect(SettingsRelocation.move(source.path, to: destination) == .failed(errno: ENOENT))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func errorsMapToOutcomes() {
        #expect(SettingsRelocation.outcome(errno: EEXIST, destination: "/d") == .nameTaken("/d"))
        #expect(SettingsRelocation.outcome(errno: ENOTEMPTY, destination: "/d") == .nameTaken("/d"))
        #expect(SettingsRelocation.outcome(errno: EXDEV, destination: "/d") == .otherVolume)
        #expect(SettingsRelocation.outcome(errno: EACCES, destination: "/d") == .failed(errno: EACCES))
    }
}
