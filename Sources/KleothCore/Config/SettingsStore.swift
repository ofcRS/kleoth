import Foundation

/// The raw Keychain calls for the one service the settings live in. The app's
/// adapter makes the `SecItem*` calls (and none on a demo launch); tests use a
/// fake. Statuses are `OSStatus` values (`SettingsKeychainStatus`).
public protocol SettingsKeychain: Sendable {
    /// The item's data, or why there is none.
    func copy(account: String) -> (status: Int32, data: Data?)
    /// Creates the item; `errSecDuplicateItem` when it is already there.
    func add(account: String, data: Data) -> Int32
    /// Replaces the item's data; `errSecItemNotFound` when there is none.
    func update(account: String, data: Data) -> Int32
    func delete(account: String) -> Int32
}

/// Where the item is written: off the caller's thread, one write at a time,
/// in the order they were made (the app: one serial queue).
public protocol SettingsWriteQueue: Sendable {
    func async(_ work: @escaping @Sendable () -> Void)
}

/// The settings item's state machine (design
/// `docs/plans/2026-12-09-settings-unavailable.md`): one blocking read that
/// returns what it found and installs nothing, the install on the caller's
/// thread of choice (the app: the main thread, right before it reloads), a
/// cache every read of a value answers from, and one write path with the gate
/// inside it.
///
/// - `read()` maps the item's status (`SettingsReadOutcome`); a missing item
///   is a first run, and the legacy per-value items are folded into a new
///   item that is ADDED, never updated: "missing" can be stale by then, and an
///   update would replace an item that appeared meanwhile. A duplicate is read
///   again. Legacy items are deleted only after the add.
/// - `install(_:)` makes the outcome current. Once available, the settings
///   stay so for the life of the store.
/// - Every write (`set`, `delete`, `update`) is refused unless the settings
///   are available (`SettingsWriteGate`). An accepted change is in the cache
///   at once and written to the item on the write queue: each write writes
///   the latest values, so a write the Keychain refused is carried by the
///   next one. A refused write is never counted as written: the store stays
///   `isBehind`, reports `writeFailed` (the app says "Your last change wasn't
///   saved"), and `writePending()` (Try Again, the quit) writes once more;
///   the write that gets through reports `writeRecovered`.
public final class SettingsStore: @unchecked Sendable {
    /// What the store did, for the app's log: counts and statuses only.
    public enum Event: Equatable, Sendable {
        case readLoaded(keys: Int)
        case readUnavailable(status: Int32)
        case created(migratedKeys: Int)
        case createFailed(status: Int32)
        case foundOnCreate
        case writeRefused(SettingsAvailability)
        /// A write the Keychain refused: memory holds the change, the item
        /// does not (`isBehind`) until a later write gets through.
        case writeFailed(status: Int32)
        /// The first write that got through after a failed one: the item
        /// holds everything memory does again.
        case writeRecovered
    }

    private let keychain: SettingsKeychain
    private let account: String
    private let legacyAccounts: [String]
    private let writes: SettingsWriteQueue
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock()
    /// The stored values: nil until a read is installed.
    private var cache: [String: String]?
    private var state: SettingsAvailability
    /// Bumped by every accepted change; `written` is the last one the item holds.
    private var generation = 0
    private var written = 0
    private var lastStatus: Int32?

    /// `seed`: a store that never reads (a demo launch): available at once
    /// with these values.
    public init(
        keychain: SettingsKeychain,
        account: String,
        legacyAccounts: [String],
        writes: SettingsWriteQueue,
        seed: [String: String]? = nil,
        onEvent: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.keychain = keychain
        self.account = account
        self.legacyAccounts = legacyAccounts
        self.writes = writes
        self.onEvent = onEvent
        cache = seed
        state = seed == nil ? .loading : .available
    }

    public var availability: SettingsAvailability { lock.withLock { state } }

    /// The status of the last write that reached the Keychain (nil before any).
    public var lastWriteStatus: Int32? { lock.withLock { lastStatus } }

    /// Whether memory holds a change the item does not (a write in the queue,
    /// or one the Keychain refused).
    public var isBehind: Bool { lock.withLock { written < generation } }

    /// Writes once more, on the write queue, if the item is behind memory —
    /// the quit (so a refused write gets one last try) and "Try Again". Then
    /// calls `completion` (on the write queue), written or not.
    public func writePending(completion: (@Sendable () -> Void)? = nil) {
        writes.async { [self] in
            flush()
            completion?()
        }
    }

    /// The stored value, from the cache; nil when there is none or the
    /// settings are not available. Never touches the Keychain.
    public func get(_ key: String) -> String? {
        lock.withLock { cache?[key] }
    }

    // MARK: - Reading

    /// One read of the item, and the migration when it is missing. BLOCKS
    /// while macOS shows its prompt; never call it on the main thread.
    /// Installs nothing: pass the outcome to `install(_:)`. Never `.missing`.
    public func read() -> SettingsReadOutcome {
        let (status, data) = keychain.copy(account: account)
        let outcome = SettingsReadOutcome.classify(status: status, data: data)
        switch outcome {
        case .loaded(let values):
            onEvent(.readLoaded(keys: values.count))
            return outcome
        case .unavailable(let status):
            onEvent(.readUnavailable(status: status))
            return outcome
        case .missing:
            return createItem()
        }
    }

    /// A first run: the legacy values (if any) become the item, added only.
    private func createItem() -> SettingsReadOutcome {
        var reads: [(account: String, read: SettingsLegacyRead)] = []
        for legacy in legacyAccounts {
            let (status, data) = keychain.copy(account: legacy)
            switch status {
            case SettingsKeychainStatus.success:
                // An undecodable legacy value was never migrated; it stays skipped.
                if let data, let value = String(data: data, encoding: .utf8) {
                    reads.append((legacy, .value(value)))
                } else {
                    reads.append((legacy, .absent))
                }
            case SettingsKeychainStatus.itemNotFound:
                reads.append((legacy, .absent))
            default:
                reads.append((legacy, .unavailable(status: status)))
            }
        }
        switch SettingsLegacyMigration.plan(reads) {
        case .unavailable(let status):
            onEvent(.readUnavailable(status: status))
            return .unavailable(status: status)
        case .migrate(let values, let delete):
            guard let data = Self.encode(values) else {
                return .unavailable(status: SettingsKeychainStatus.decode)
            }
            let status = keychain.add(account: account, data: data)
            switch status {
            case SettingsKeychainStatus.success:
                // The new item holds these values; the per-value items go.
                for legacy in delete { _ = keychain.delete(account: legacy) }
                onEvent(.created(migratedKeys: delete.count))
                return .loaded(values)
            case SettingsKeychainStatus.duplicateItem:
                // It appeared since the read said missing: read it, never write over it.
                onEvent(.foundOnCreate)
                let (again, againData) = keychain.copy(account: account)
                switch SettingsReadOutcome.classify(status: again, data: againData) {
                case .loaded(let found):
                    onEvent(.readLoaded(keys: found.count))
                    return .loaded(found)
                case .unavailable(let status):
                    onEvent(.readUnavailable(status: status))
                    return .unavailable(status: status)
                case .missing:
                    return .unavailable(status: SettingsKeychainStatus.duplicateItem)
                }
            default:
                onEvent(.createFailed(status: status))
                return .unavailable(status: status)
            }
        }
    }

    /// Makes a read's outcome current (the app: on the main thread, right
    /// before it reloads, so nothing sees the settings as read while the app
    /// still runs on the withheld ones). Once available, stays available.
    @discardableResult
    public func install(_ outcome: SettingsReadOutcome) -> SettingsAvailability {
        lock.withLock {
            guard !state.isAvailable else { return state }
            switch outcome {
            case .loaded(let values):
                cache = values
                state = .available
            case .unavailable(let status):
                state = .unavailable(status: status)
            case .missing:
                state = .unavailable(status: SettingsKeychainStatus.itemNotFound)
            }
            return state
        }
    }

    // MARK: - Writing (the one write path)

    /// Applies `change` to the stored values if the gate allows it; nil when
    /// refused. A change that alters nothing schedules no write.
    private func change(_ change: ([String: String]) -> [String: String]) -> [String: String]? {
        lock.lock()
        guard SettingsWriteGate.allows(state), let current = cache else {
            let refused = state
            lock.unlock()
            onEvent(.writeRefused(refused))
            return nil
        }
        let next = change(current)
        let changed = next != current
        if changed {
            cache = next
            generation += 1
        }
        lock.unlock()
        if changed { writes.async { [self] in flush() } }
        return next
    }

    /// Writes the latest values if the item does not hold them yet (on the
    /// write queue).
    private func flush() {
        let pending: (values: [String: String], generation: Int)? = lock.withLock {
            guard written < generation, let cache else { return nil }
            return (cache, generation)
        }
        guard let pending, let data = Self.encode(pending.values) else { return }
        var status = keychain.update(account: account, data: data)
        if status == SettingsKeychainStatus.itemNotFound {
            // Deleted from outside since it was read: the app's values are the user's.
            status = keychain.add(account: account, data: data)
        }
        let recovered: Bool = lock.withLock {
            let failedBefore = lastStatus.map { $0 != SettingsKeychainStatus.success } ?? false
            lastStatus = status
            // Only a write that got through counts: a refused one leaves the
            // item behind, and the next flush writes everything again.
            guard status == SettingsKeychainStatus.success else { return false }
            written = max(written, pending.generation)
            return failedBefore
        }
        if status != SettingsKeychainStatus.success {
            onEvent(.writeFailed(status: status))
        } else if recovered {
            onEvent(.writeRecovered)
        }
    }

    /// Stores `value` under `key` (empty = remove). False when refused: the
    /// settings were not read, and nothing changes.
    @discardableResult
    public func set(_ value: String, for key: String) -> Bool {
        change { SettingsWriteGate.applying(value, for: key, to: $0) } != nil
    }

    @discardableResult
    public func delete(_ key: String) -> Bool {
        set("", for: key)
    }

    /// Read-modify-write of one key under the lock, so a value built from
    /// the stored one (a JSON map) is merged into what the store holds now.
    /// Returns the value written (empty = removed), or nil when refused.
    public func update(_ key: String, _ transform: (String?) -> String) -> String? {
        var written: String?
        let result = change { values in
            let value = transform(values[key])
            written = value
            return SettingsWriteGate.applying(value, for: key, to: values)
        }
        return result == nil ? nil : written
    }

    private static func encode(_ values: [String: String]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(values)
    }
}
