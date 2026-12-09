import Foundation
import Security
import os
import KleothCore

/// The macOS Keychain item that holds every app setting and credential.
///
/// All values live in ONE generic-password item (service `dev.kleoth`,
/// account `settings`) holding a JSON object of strings, so the system's
/// permission dialog can appear at most once per launch. (Each value used to
/// be its own item: a burst of prompts on every start.) The item is read
/// ONCE per launch, off the main thread (`SettingsAccess`), into an
/// in-memory cache; every `get` answers from that cache and never touches
/// the Keychain.
///
/// A self-signed build has no Team ID, so the item's partition list and ACL
/// trust only the exact build (cdhash) that last read it: the first read
/// after every update shows macOS's "allow access" prompt. Click **Always
/// Allow**. A read the prompt does not let through — Deny, Cancel, the Mac
/// asleep under it, no UI allowed — is UNAVAILABLE, never "no value"
/// (`SettingsReadOutcome`, design `docs/plans/2026-12-09-settings-unavailable.md`):
/// `get` then answers nil, and every write — a set or a delete, of one key or
/// many — is refused here, in the one write path (`SettingsWriteGate`), so
/// nothing the app showed meanwhile can replace the stored values.
///
/// Legacy per-value items are migrated when the item is missing, and deleted
/// only after their values were folded in; a legacy item that can't be read
/// makes the settings unavailable and touches nothing. Values are never
/// logged or printed; the log (category `Settings`) carries outcomes and
/// `OSStatus` codes only. A demo launch never calls `SecItem*`: it starts
/// from a fixed seed and its writes stay in memory.
public enum Keychain {
    /// The Keychain service identifier shared by every Kleoth item.
    public static let service = "dev.kleoth"

    /// Account name of the single consolidated settings item.
    static let consolidatedAccount = "settings"

    /// Well-known account names used by the app (now keys inside the
    /// consolidated item; previously each was its own keychain item).
    public enum Account {
        public static let elevenLabsKey = "elevenlabs_api_key"
        public static let openRouterKey = "openrouter_api_key"
        public static let outputDir = "output_dir"
        public static let defaultModel = "default_model"
        public static let transcriptionLanguage = "transcription_language"
        /// "true" to transcribe automatically after a recording stops; anything
        /// else (or absent — the default) leaves recordings as "Untranscribed"
        /// until the user picks an engine. New key: no legacy item to migrate.
        public static let autoTranscribe = "auto_transcribe"
        public static let consentAcknowledged = "consent_acknowledged"
        /// The user's display name — labels their own voice (`speaker_0`) in
        /// transcripts instead of the generic "You". Set during onboarding.
        public static let userName = "user_name"
        /// "true" once the first-run onboarding window has been completed (or
        /// skipped), so it never auto-opens again.
        public static let onboardingCompleted = "onboarding_completed"
        /// "true" (strict) enables the global fn+shift dictation hotkey; absent
        /// or anything else keeps it off — including on existing installs.
        /// New key: NOT in `legacyAccounts`.
        public static let dictationEnabled = "dictation_enabled"
        /// OpenRouter slug for the dictation "polish" call (default
        /// `DictationDefaults.polishModel`; passed through `ModelCatalog.migrating`).
        /// New key: NOT in `legacyAccounts`.
        public static let dictationModel = "dictation_model"
        /// "true" (strict) runs the polish call on every dictation; absent or
        /// anything else lets `PolishGate` paste short / chat-app dictations
        /// as heard. New key: NOT in `legacyAccounts`.
        public static let dictationPolishAlways = "dictation_polish_always"
        /// "false" stops dictation reading the field it goes into (the
        /// selection and the text around the caret); absent or anything else
        /// keeps it on — the reverse of the strict opt-ins above, since the
        /// setting is on by default. Stored as "true"/"false" like
        /// `dictationPolishAlways`. New key: NOT in `legacyAccounts`.
        public static let dictationContext = "dictation_context"
        /// The microphone pick: a CoreAudio device UID, or "" for Automatic
        /// (an explicit empty value overrides a `config.json` pick). Honoured
        /// by meeting recordings, dictation and screen recordings alike.
        /// New key: NOT in `legacyAccounts`.
        public static let inputDevice = "input_device"
        /// The AI provider pick: an `AIProvider` raw value, or "" / "auto" for
        /// Automatic (an explicit empty value overrides a `config.json` pick).
        /// New key: NOT in `legacyAccounts`.
        public static let aiProvider = "ai_provider"
        /// API root of the local OpenAI-compatible server (Ollama / LM Studio).
        public static let localServerURL = "local_server_url"
        /// Optional bearer token for that server.
        public static let localServerKey = "local_server_key"
        /// JSON map of per-provider, per-task models (`ProviderSettings.modelsJSON`).
        public static let aiModels = "ai_models"
        /// The meeting-cover engine: a `CoverEngine` raw value, or `"off"`
        /// (`CoverEngine.offValue`) for Off — the default, and never written
        /// empty, which would delete the key. New key: NOT in `legacyAccounts`.
        public static let coverEngine = "cover_engine"
        /// `"false"` draws covers only when asked for in History; anything
        /// else (or absent) draws one after each summary. New key: NOT in
        /// `legacyAccounts`.
        public static let coverAutomatic = "cover_automatic"
        /// A `CoverStyle` raw value, or `"auto"` for Automatic (the scene step
        /// picks by mood). New key: NOT in `legacyAccounts`.
        public static let coverStyle = "cover_style"
        /// JSON map of per-engine image models (`CoverSettings.modelsJSON`).
        /// New key: NOT in `legacyAccounts`.
        public static let coverModels = "cover_models"
        /// "true" (strict) offers to record calls; absent or anything else is off. New key: NOT in `legacyAccounts`.
        public static let meetingDetection = "meeting_detection"
        /// JSON object string, source key → name (`MeetingDetectionIgnored`). New key: NOT in `legacyAccounts`.
        public static let meetingDetectionIgnored = "meeting_detection_ignored"
        /// "true" (strict) sends personal context with each summary
        /// (`Settings.personalContextKey`). New key: NOT in `legacyAccounts`.
        public static let personalContext = "personal_context"
    }

    /// Every legacy per-value account, for the one-time migration.
    private static let legacyAccounts: [String] = [
        Account.elevenLabsKey,
        Account.openRouterKey,
        Account.outputDir,
        Account.defaultModel,
        Account.transcriptionLanguage,
        Account.consentAcknowledged,
    ]

    /// A write that did not reach the item.
    enum WriteError: Error {
        /// The settings could not be read: no write goes through.
        case unavailable
        /// A `SecItem*` call failed.
        case keychain(OSStatus)
        /// The values could not be encoded.
        case encoding
    }

    private static let log = Logger(subsystem: "dev.kleoth", category: "Settings")

    // MARK: - State (behind `lock`)

    private static let lock = NSLock()
    /// The stored values: set only by a read that got through (or a first
    /// run that created the item), kept in step by every write. nil while
    /// the settings can't be read.
    nonisolated(unsafe) private static var cache: [String: String]? = DemoMode.isOn ? DemoMode.keychainSeed : nil
    nonisolated(unsafe) private static var state: SettingsAvailability = DemoMode.isOn ? .available : .loading

    /// Whether the settings were read (always on a demo launch).
    static var availability: SettingsAvailability {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    static var isAvailable: Bool { availability.isAvailable }

    // MARK: - Reading

    /// The value stored under `account`, from the cache: nil when there is
    /// none — or when the settings can't be read, which a caller that
    /// decides anything tells apart through `isAvailable`. Never touches the
    /// Keychain, so it never blocks and never prompts.
    public static func get(_ account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cache?[account]
    }

    /// One read of the item, and the legacy migration when it is missing.
    /// BLOCKS while macOS shows its prompt — for hours, if nobody answers —
    /// so it is NEVER called on the main thread (`SettingsAccess` runs it on
    /// its own queue). The lock is not held while the Keychain is asked, so a
    /// `get` on the main thread meanwhile answers at once. Once the settings
    /// were read this launch, it reads nothing again.
    static func readFromKeychain() -> SettingsAvailability {
        let current = availability
        if current.isAvailable { return current }
        let outcome = readOutcome()
        lock.lock()
        defer { lock.unlock() }
        switch outcome {
        case .loaded(let values):
            cache = values
            state = .available
        case .unavailable(let status):
            state = .unavailable(status: status)
        case .missing:
            // `readOutcome` turns a missing item into the migration's result;
            // never "no value" either way.
            state = .unavailable(status: SettingsKeychainStatus.itemNotFound)
        }
        return state
    }

    /// What the item holds: its values, or why it can't be read. A missing
    /// item is a first run (or a pre-consolidation install): the legacy
    /// items are folded into a new item, which then holds the values.
    private static func readOutcome() -> SettingsReadOutcome {
        let (status, data) = copyItemData(account: consolidatedAccount)
        let outcome = SettingsReadOutcome.classify(status: status, data: data)
        switch outcome {
        case .loaded(let values):
            log.notice("settings read: loaded, \(values.count, privacy: .public) keys")
            return outcome
        case .unavailable(let status):
            log.error("settings read: unavailable, OSStatus \(status, privacy: .public)")
            return outcome
        case .missing:
            return migrateLegacy()
        }
    }

    /// The one-time migration from one item per value
    /// (`SettingsLegacyMigration`): nothing is written or deleted unless
    /// every legacy item could be read, and the legacy items go only after
    /// the new item holds their values. A new item that can't be written
    /// leaves the settings unavailable — it may exist after all, behind an
    /// ACL that hid it — rather than running on an empty map.
    private static func migrateLegacy() -> SettingsReadOutcome {
        var reads: [(account: String, read: SettingsLegacyRead)] = []
        for account in legacyAccounts {
            let (status, data) = copyItemData(account: account)
            switch status {
            case errSecSuccess:
                // An undecodable legacy value was never migrated; it stays skipped.
                if let data, let string = String(data: data, encoding: .utf8) {
                    reads.append((account, .value(string)))
                } else {
                    reads.append((account, .absent))
                }
            case errSecItemNotFound:
                reads.append((account, .absent))
            default:
                reads.append((account, .unavailable(status: status)))
            }
        }
        switch SettingsLegacyMigration.plan(reads) {
        case .unavailable(let status):
            log.error("settings read: missing, a legacy item unavailable, OSStatus \(status, privacy: .public)")
            return .unavailable(status: status)
        case .migrate(let values, let delete):
            do {
                try upsertItemData(try encode(values), account: consolidatedAccount)
            } catch WriteError.keychain(let status) {
                log.error("settings read: missing, the new item could not be written, OSStatus \(status, privacy: .public)")
                return .unavailable(status: status)
            } catch {
                return .unavailable(status: SettingsKeychainStatus.decode)
            }
            // The new item owns these values; the per-value items go so they never prompt again.
            for account in delete { deleteItem(account: account) }
            log.notice("settings read: missing, created, \(delete.count, privacy: .public) legacy keys migrated")
            return .loaded(values)
        }
    }

    // MARK: - Writing (the one write path)

    /// Applies `change` to the stored values and writes the item — only when
    /// the settings were read (`SettingsWriteGate`); refused otherwise, set
    /// or delete alike. A change that leaves the values as they are writes
    /// nothing.
    @discardableResult
    private static func write(_ change: ([String: String]) -> [String: String]) throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard SettingsWriteGate.allows(state), let current = cache else {
            if case .unavailable(let status) = state {
                log.error("settings write refused: settings unavailable, OSStatus \(status, privacy: .public)")
            } else {
                log.error("settings write refused: settings not read yet")
            }
            throw WriteError.unavailable
        }
        let next = change(current)
        guard next != current else { return current }
        do {
            try upsertItemData(try encode(next), account: consolidatedAccount)
        } catch WriteError.keychain(let status) {
            log.error("settings write failed: OSStatus \(status, privacy: .public)")
            throw WriteError.keychain(status)
        }
        cache = next
        return next
    }

    /// Stores `value` under `account`; an empty value removes the entry
    /// ("clear this field"). Returns whether the item now holds it: false
    /// when the settings can't be read (nothing is written) or the Keychain
    /// refused the write.
    @discardableResult
    public static func set(_ value: String, _ account: String) -> Bool {
        do {
            try write { SettingsWriteGate.applying(value, for: account, to: $0) }
            return true
        } catch {
            return false
        }
    }

    /// Removes the entry under `account`; false when refused (see `set`).
    @discardableResult
    public static func delete(_ account: String) -> Bool {
        set("", account)
    }

    /// Read-modify-write of one key under the lock, so a value built from
    /// the stored one (a JSON map) is merged into what the item holds NOW,
    /// never into a copy held in memory. `transform` gets the stored value
    /// (nil when absent) and returns the new one (empty = remove). Returns
    /// the value written, or nil when refused.
    static func update(_ account: String, _ transform: (String?) -> String) -> String? {
        var written: String?
        do {
            try write { values in
                let value = transform(values[account])
                written = value
                return SettingsWriteGate.applying(value, for: account, to: values)
            }
            return written
        } catch {
            return nil
        }
    }

    // MARK: - Raw item plumbing

    private static func encode(_ values: [String: String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(values) else { throw WriteError.encoding }
        return data
    }

    /// One item's status and data. Every `SecItem*` call goes through these
    /// three functions; a demo launch makes none, even from a path the gates
    /// above missed.
    private static func copyItemData(account: String) -> (OSStatus, Data?) {
        if DemoMode.isOn { return (errSecItemNotFound, nil) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    /// Creates or updates one keychain item with the given raw data.
    private static func upsertItemData(_ data: Data, account: String) throws {
        if DemoMode.isOn { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw WriteError.keychain(addStatus) }
        default:
            throw WriteError.keychain(updateStatus)
        }
    }

    /// Deletes one legacy item, ignoring failures (missing item, etc.).
    private static func deleteItem(account: String) {
        if DemoMode.isOn { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
