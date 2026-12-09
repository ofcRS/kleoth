import Foundation
import Testing
@testable import KleothCore

// The settings item's state machine (`SettingsStore`) over a fake Keychain:
// what a read comes to, that a read installs nothing by itself, the write
// gate inside every write, writes off the caller's thread in order, and the
// legacy migration's order (add only, never update). Design
// `docs/plans/2026-12-09-settings-unavailable.md` §9.

/// A Keychain for one service, in memory, recording every call.
final class FakeSettingsKeychain: SettingsKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var forcedCopy: [String: Int32] = [:]
    private var updateResults: [Int32] = []
    private(set) var callLog: [String] = []
    /// Runs inside `add`, before it looks: another process creating the item meanwhile.
    var beforeAdd: (@Sendable () -> Void)?

    func store(_ data: Data, account: String) {
        lock.withLock { items[account] = data }
    }

    func item(_ account: String) -> Data? {
        lock.withLock { items[account] }
    }

    /// `copy(account:)` answers this status (no data) instead of the item.
    func failCopy(of account: String, with status: Int32) {
        lock.withLock { forcedCopy[account] = status }
    }

    /// The next `update` calls answer these statuses, in order, without writing.
    func failNextUpdates(_ statuses: [Int32]) {
        lock.withLock { updateResults = statuses }
    }

    var calls: [String] { lock.withLock { callLog } }

    func copy(account: String) -> (status: Int32, data: Data?) {
        lock.withLock {
            callLog.append("copy \(account)")
            if let status = forcedCopy[account] { return (status, nil) }
            guard let data = items[account] else { return (SettingsKeychainStatus.itemNotFound, nil) }
            return (SettingsKeychainStatus.success, data)
        }
    }

    func add(account: String, data: Data) -> Int32 {
        beforeAdd?()
        return lock.withLock {
            callLog.append("add \(account)")
            if items[account] != nil { return SettingsKeychainStatus.duplicateItem }
            items[account] = data
            return SettingsKeychainStatus.success
        }
    }

    func update(account: String, data: Data) -> Int32 {
        lock.withLock {
            callLog.append("update \(account)")
            if !updateResults.isEmpty { return updateResults.removeFirst() }
            guard items[account] != nil else { return SettingsKeychainStatus.itemNotFound }
            items[account] = data
            return SettingsKeychainStatus.success
        }
    }

    func delete(account: String) -> Int32 {
        lock.withLock {
            callLog.append("delete \(account)")
            return items.removeValue(forKey: account) == nil ? SettingsKeychainStatus.itemNotFound : SettingsKeychainStatus.success
        }
    }
}

/// Writes queued here run only when the test says so.
final class ManualWriteQueue: SettingsWriteQueue, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [@Sendable () -> Void] = []

    func async(_ work: @escaping @Sendable () -> Void) {
        lock.withLock { pending.append(work) }
    }

    var count: Int { lock.withLock { pending.count } }

    func runAll() {
        while true {
            let next: (@Sendable () -> Void)? = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
            guard let next else { return }
            next()
        }
    }
}

/// A completion seen from the test thread.
final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func mark() { lock.withLock { flag = true } }
    var done: Bool { lock.withLock { flag } }
}

/// The store's events, in order.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SettingsStore.Event] = []
    func append(_ event: SettingsStore.Event) { lock.withLock { events.append(event) } }
    var all: [SettingsStore.Event] { lock.withLock { events } }
}

private func json(_ values: [String: String]) -> Data {
    try! JSONEncoder().encode(values)
}

private func decoded(_ data: Data?) -> [String: String]? {
    data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
}

private let account = "settings"
private let legacy = ["elevenlabs_api_key", "output_dir"]

private func makeStore(_ keychain: FakeSettingsKeychain, _ writes: ManualWriteQueue = ManualWriteQueue()) -> SettingsStore {
    SettingsStore(keychain: keychain, account: account, legacyAccounts: legacy, writes: writes)
}

@Suite struct SettingsStoreReadTests {
    @Test func aStoredItemReadsAsItsValues() {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["openrouter_api_key": "k", "output_dir": "/m"]), account: account)
        #expect(makeStore(keychain).read() == .loaded(["openrouter_api_key": "k", "output_dir": "/m"]))
    }

    @Test(arguments: [Int32(-128), -25308, -25293, -60008, -34018])
    func aRefusedReadIsUnavailableAndWritesNothing(status: Int32) {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["k": "v"]), account: account)
        keychain.failCopy(of: account, with: status)
        #expect(makeStore(keychain).read() == .unavailable(status: status))
        #expect(!keychain.calls.contains { $0.hasPrefix("add") || $0.hasPrefix("update") || $0.hasPrefix("delete") })
        #expect(decoded(keychain.item(account)) == ["k": "v"])
    }

    @Test func anUndecodableItemIsUnavailableAndKept() {
        let keychain = FakeSettingsKeychain()
        keychain.store(Data("not json".utf8), account: account)
        #expect(makeStore(keychain).read() == .unavailable(status: SettingsKeychainStatus.decode))
        #expect(keychain.item(account) == Data("not json".utf8))
        #expect(keychain.calls == ["copy settings"])
    }

    /// The read runs off the main thread; what it found is installed on the
    /// main thread right before the app reloads (review item 3): until then
    /// nothing reads as available, and writes are refused.
    @Test func aReadInstallsNothingByItself() {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["user_name": "Ann"]), account: account)
        let store = makeStore(keychain)
        let outcome = store.read()
        #expect(store.availability == .loading)
        #expect(store.get("user_name") == nil)
        #expect(!store.set("x", for: "user_name"))
        #expect(store.install(outcome) == .available)
        #expect(store.get("user_name") == "Ann")
    }

    @Test func anUnavailableReadInstallsItsStatus() {
        let store = makeStore(FakeSettingsKeychain())
        #expect(store.install(.unavailable(status: -128)) == .unavailable(status: -128))
        #expect(store.get("anything") == nil)
    }

    /// Once read, the settings stay read for the launch.
    @Test func aLaterFailureNeverUndoesARead() {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["a": "1"]), account: account)
        let store = makeStore(keychain)
        store.install(store.read())
        #expect(store.install(.unavailable(status: -128)) == .available)
        #expect(store.get("a") == "1")
    }

    @Test func aSeededStoreIsReadAtOnceAndNeverReadsTheKeychain() {
        let keychain = FakeSettingsKeychain()
        let store = SettingsStore(keychain: keychain, account: account, legacyAccounts: legacy,
                                  writes: ManualWriteQueue(), seed: ["consent_acknowledged": "true"])
        #expect(store.availability == .available)
        #expect(store.get("consent_acknowledged") == "true")
        #expect(keychain.calls.isEmpty)
    }
}

@Suite struct SettingsStoreWriteTests {
    private func readStore(_ values: [String: String], _ writes: ManualWriteQueue = ManualWriteQueue())
        -> (SettingsStore, FakeSettingsKeychain) {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(values), account: account)
        let store = makeStore(keychain, writes)
        store.install(store.read())
        return (store, keychain)
    }

    /// The gate sits inside every write: nothing reaches the item, set,
    /// delete or update, until a read got through.
    @Test(arguments: [SettingsAvailability.loading, .unavailable(status: -128), .unavailable(status: -25308)])
    func everyWriteIsRefusedUntilARead(availability: SettingsAvailability) {
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["openrouter_api_key": "real"]), account: account)
        let writes = ManualWriteQueue()
        let store = makeStore(keychain, writes)
        if case .unavailable(let status) = availability { store.install(.unavailable(status: status)) }
        #expect(!store.set("from-config", for: "openrouter_api_key"))
        #expect(!store.delete("openrouter_api_key"))
        #expect(store.update("ai_models") { _ in "{}" } == nil)
        writes.runAll()
        #expect(writes.count == 0)
        #expect(!keychain.calls.contains { $0.hasPrefix("add") || $0.hasPrefix("update") || $0.hasPrefix("delete") })
        #expect(decoded(keychain.item(account)) == ["openrouter_api_key": "real"])
    }

    /// Writes leave the caller's thread (a write can wait on macOS like a
    /// read): the value is in the cache at once, the item is written on the
    /// write queue (review item 6).
    @Test func writesRunOnTheWriteQueue() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        #expect(store.set("2", for: "b"))
        #expect(store.get("b") == "2")
        #expect(!keychain.calls.contains { $0.hasPrefix("update") })
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["a": "1", "b": "2"])
    }

    @Test func writesKeepTheirOrder() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore([:], writes)
        store.set("1", for: "k")
        store.set("2", for: "k")
        store.delete("k")
        store.set("3", for: "other")
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["other": "3"])
    }

    @Test func anUnchangedValueWritesNothing() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        #expect(store.set("1", for: "a"))
        writes.runAll()
        #expect(!keychain.calls.contains { $0.hasPrefix("update") })
    }

    /// A write the Keychain refused is not lost from the item for good: the
    /// next write carries every value the app holds.
    @Test func aFailedWriteIsCarriedByTheNext() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        keychain.failNextUpdates([-61])
        #expect(store.set("2", for: "b"))
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["a": "1"])
        #expect(store.lastWriteStatus == -61)
        store.set("3", for: "c")
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["a": "1", "b": "2", "c": "3"])
        #expect(store.lastWriteStatus == 0)
    }

    /// Re-review S7: a write the Keychain refused must not count as written.
    /// Two changes queue two writes; the first fails, so the second must
    /// still write (both values), not be skipped as already done.
    @Test func aFailedWriteIsNotCountedAsWritten() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        store.set("2", for: "b")
        store.set("3", for: "c")
        keychain.failNextUpdates([-61])
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["a": "1", "b": "2", "c": "3"])
        #expect(store.lastWriteStatus == 0)
        #expect(!store.isBehind)
    }

    /// Re-review (a): the quit (and Try Again) writes once more when the
    /// item is behind memory — with no new change to carry it.
    @Test func writePendingWritesWhatAFailedWriteLeftBehind() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        keychain.failNextUpdates([-25308])
        store.set("2", for: "b")
        writes.runAll()
        #expect(store.isBehind)
        #expect(store.lastWriteStatus == -25308)
        let finished = Finished()
        store.writePending { finished.mark() }
        writes.runAll()
        #expect(finished.done)
        #expect(decoded(keychain.item(account)) == ["a": "1", "b": "2"])
        #expect(!store.isBehind)
        #expect(store.lastWriteStatus == 0)
    }

    /// Nothing behind: `writePending` writes nothing and still finishes.
    @Test func writePendingWithNothingBehindWritesNothing() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["a": "1"], writes)
        let finished = Finished()
        store.writePending { finished.mark() }
        writes.runAll()
        #expect(finished.done)
        #expect(!keychain.calls.contains { $0.hasPrefix("update") })
    }

    /// The app shows "Your last change wasn't saved" on a failure and clears
    /// it on the next write that gets through: both are events.
    @Test func aFailureAndItsRecoveryAreReported() {
        let writes = ManualWriteQueue()
        let keychain = FakeSettingsKeychain()
        keychain.store(json(["a": "1"]), account: account)
        let events = EventLog()
        let store = SettingsStore(keychain: keychain, account: account, legacyAccounts: legacy, writes: writes,
                                  onEvent: { events.append($0) })
        store.install(store.read())
        keychain.failNextUpdates([-128])
        store.set("2", for: "b")
        writes.runAll()
        store.writePending()
        writes.runAll()
        let reported = events.all.filter {
            switch $0 {
            case .writeFailed, .writeRecovered: return true
            default: return false
            }
        }
        #expect(reported == [.writeFailed(status: -128), .writeRecovered])
    }

    @Test func updateMergesIntoTheStoredValue() {
        let writes = ManualWriteQueue()
        let (store, keychain) = readStore(["ai_models": "A"], writes)
        #expect(store.update("ai_models") { ($0 ?? "") + "B" } == "AB")
        writes.runAll()
        #expect(decoded(keychain.item(account)) == ["ai_models": "AB"])
    }
}

@Suite struct SettingsStoreMigrationTests {
    @Test func aFirstRunCreatesTheItem() {
        let keychain = FakeSettingsKeychain()
        let store = makeStore(keychain)
        #expect(store.read() == .loaded([:]))
        #expect(decoded(keychain.item(account)) == [:])
    }

    /// The legacy items go only after the new item holds their values.
    @Test func legacyValuesAreAddedFirstThenTheirItemsDeleted() {
        let keychain = FakeSettingsKeychain()
        keychain.store(Data("key".utf8), account: "elevenlabs_api_key")
        let store = makeStore(keychain)
        #expect(store.read() == .loaded(["elevenlabs_api_key": "key"]))
        let calls = keychain.calls
        let added = calls.firstIndex(of: "add settings")
        let deleted = calls.firstIndex(of: "delete elevenlabs_api_key")
        #expect(added != nil && deleted != nil && added! < deleted!)
        #expect(!calls.contains("delete output_dir"))     // never read: absent
        #expect(keychain.item("elevenlabs_api_key") == nil)
    }

    @Test func anUnreadableLegacyItemTouchesNothing() {
        let keychain = FakeSettingsKeychain()
        keychain.store(Data("key".utf8), account: "elevenlabs_api_key")
        keychain.failCopy(of: "output_dir", with: -128)
        #expect(makeStore(keychain).read() == .unavailable(status: -128))
        #expect(!keychain.calls.contains { $0.hasPrefix("add") || $0.hasPrefix("update") || $0.hasPrefix("delete") })
        #expect(keychain.item("elevenlabs_api_key") == Data("key".utf8))
    }

    /// "Missing" can go stale before the new item is written (another copy
    /// of Kleoth, an item a prompt hid): the migration only ADDS, and a
    /// duplicate is read again, never updated over (review item 5).
    @Test func aMigrationNeverUpdatesAnItemThatAppeared() {
        let keychain = FakeSettingsKeychain()
        keychain.store(Data("legacy".utf8), account: "elevenlabs_api_key")
        keychain.beforeAdd = { [keychain] in
            keychain.store(json(["openrouter_api_key": "real"]), account: account)
        }
        let store = makeStore(keychain)
        #expect(store.read() == .loaded(["openrouter_api_key": "real"]))
        #expect(!keychain.calls.contains { $0.hasPrefix("update") })
        #expect(decoded(keychain.item(account)) == ["openrouter_api_key": "real"])
        // The new item was not this migration's: the legacy one stays.
        #expect(keychain.item("elevenlabs_api_key") == Data("legacy".utf8))
    }

    @Test func aNewItemThatCannotBeAddedIsUnavailable() {
        let keychain = FakeSettingsKeychain()
        keychain.beforeAdd = { [keychain] in
            keychain.store(Data("hidden".utf8), account: account)
            keychain.failCopy(of: account, with: -25293)
        }
        #expect(makeStore(keychain).read() == .unavailable(status: -25293))
        #expect(!keychain.calls.contains { $0.hasPrefix("update") })
    }
}
