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
/// many — is refused in the one write path, so nothing the app showed
/// meanwhile can replace the stored values.
///
/// The decisions live in KleothCore's `SettingsStore` (tested over a fake
/// Keychain): the read that installs nothing, the gate inside every write,
/// writes on a serial queue off the main thread, the add-only legacy
/// migration. This file is the thin adapter: the `SecItem*` calls and the
/// log. Values are never logged or printed; the log (category `Settings`)
/// carries outcomes, counts and `OSStatus` codes only. A demo launch never
/// calls `SecItem*`: it starts from a fixed seed and its writes stay in memory.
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
        /// A `CoverStyle` raw value, or `"random"` for a look picked per
        /// meeting. The values of Kleoth ≤ 0.8 (`auto`, `sketch`, …) read as
        /// Random. New key: NOT in `legacyAccounts`.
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

    private static let log = Logger(subsystem: "dev.kleoth", category: "Settings")

    /// Writes reach the item here, one at a time and in order: never on the
    /// caller's (main) thread, so a Keychain that waits (locked, busy) can't
    /// freeze the app the way the old main-thread read did.
    private static let writeQueue = DispatchQueue(label: "dev.kleoth.settings-write", qos: .utility)

    /// The state machine (KleothCore, tested over a fake Keychain). A demo
    /// launch starts available from its seed and its Keychain makes no
    /// `SecItem*` call.
    private static let store = SettingsStore(
        keychain: SecItemSettingsKeychain(service: service, demo: DemoMode.isOn),
        account: consolidatedAccount,
        legacyAccounts: legacyAccounts,
        writes: SerialSettingsWrites(queue: writeQueue),
        seed: DemoMode.isOn ? DemoMode.keychainSeed : nil,
        onEvent: logEvent
    )

    /// Whether the settings were read (always on a demo launch).
    static var availability: SettingsAvailability { store.availability }

    static var isAvailable: Bool { availability.isAvailable }

    // MARK: - Reading

    /// The value stored under `account`, from the cache: nil when there is
    /// none — or when the settings can't be read, which a caller that
    /// decides anything tells apart through `isAvailable`. Never touches the
    /// Keychain, so it never blocks and never prompts.
    public static func get(_ account: String) -> String? {
        store.get(account)
    }

    /// One read of the item, and the legacy migration when it is missing.
    /// BLOCKS while macOS shows its prompt — for hours, if nobody answers —
    /// so it is NEVER called on the main thread (`SettingsAccess` runs it on
    /// its own queue). Installs nothing: `install(_:)`, on the main thread.
    static func read() -> SettingsReadOutcome {
        store.read()
    }

    /// Makes a read's outcome current. Called by `SettingsAccess.finish` on
    /// the main thread, right before every controller reloads, so nothing
    /// sees the settings as read while the app still runs on the withheld ones.
    @MainActor
    @discardableResult
    static func install(_ outcome: SettingsReadOutcome) -> SettingsAvailability {
        store.install(outcome)
    }

    // MARK: - Writing (the one write path: `SettingsStore`)

    /// Stores `value` under `account`; an empty value removes the entry
    /// ("clear this field"). True when accepted: the value is current at
    /// once and written to the item on the write queue. False when the
    /// settings can't be read: nothing changes, nothing is written.
    @discardableResult
    public static func set(_ value: String, _ account: String) -> Bool {
        store.set(value, for: account)
    }

    /// Removes the entry under `account`; false when refused (see `set`).
    @discardableResult
    public static func delete(_ account: String) -> Bool {
        store.delete(account)
    }

    /// Read-modify-write of one key, so a value built from the stored one (a
    /// JSON map) is merged into what the item holds NOW, never into a copy
    /// held in memory. Returns the value written, or nil when refused.
    static func update(_ account: String, _ transform: (String?) -> String) -> String? {
        store.update(account, transform)
    }

    /// The item as a demo launch last wrote it, never the real one: the
    /// `settings` script checks with it that looking at Settings writes
    /// nothing. Written on the write queue; read it after `flushWrites()`.
    nonisolated(unsafe) static var demoItem: Data?

    /// Waits (at most `timeout`) for the writes already made to reach the
    /// item: the quit, so a change made just before it is not lost. Behind
    /// the queued writes it writes once more if the item is still behind
    /// memory (a write the Keychain refused gets one last try).
    static func flushWrites(timeout: TimeInterval = 2) {
        let done = DispatchSemaphore(value: 0)
        store.writePending { done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            log.error("settings write: still waiting at quit")
        } else if store.isBehind {
            log.error("settings write: a change was not saved at quit, OSStatus \(store.lastWriteStatus ?? 0, privacy: .public)")
        }
    }

    /// "Try Again" after a write the Keychain refused: writes everything
    /// memory holds once more, on the write queue.
    static func retryWrites() {
        store.writePending()
    }

    /// Outcomes and `OSStatus` codes only: never a value or a key's content.
    private static func logEvent(_ event: SettingsStore.Event) {
        switch event {
        case .readLoaded(let keys):
            log.notice("settings read: loaded, \(keys, privacy: .public) keys")
        case .readUnavailable(let status):
            log.error("settings read: unavailable, OSStatus \(status, privacy: .public)")
        case .created(let migrated):
            log.notice("settings read: missing, created, \(migrated, privacy: .public) legacy keys migrated")
        case .createFailed(let status):
            log.error("settings read: missing, the new item could not be added, OSStatus \(status, privacy: .public)")
        case .foundOnCreate:
            log.notice("settings read: missing, then found when adding it; read again")
        case .writeRefused(let availability):
            if case .unavailable(let status) = availability {
                log.error("settings write refused: settings unavailable, OSStatus \(status, privacy: .public)")
            } else {
                log.error("settings write refused: settings not read yet")
            }
        case .writeFailed(let status):
            log.error("settings write failed: OSStatus \(status, privacy: .public)")
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SettingsAccess.shared.writeFailed(status: status) }
            }
        case .writeRecovered:
            log.notice("settings write: saved again after a failed write")
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SettingsAccess.shared.writeRecovered() }
            }
        }
    }
}

/// The real Keychain for one service: the only `SecItem*` calls for the
/// settings. A demo launch makes none (reads find nothing, writes succeed in
/// memory), even from a path the gates missed.
private struct SecItemSettingsKeychain: SettingsKeychain {
    let service: String
    let demo: Bool

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func copy(account: String) -> (status: Int32, data: Data?) {
        if demo { return (errSecItemNotFound, nil) }
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    func add(account: String, data: Data) -> Int32 {
        if demo {
            Keychain.demoItem = data
            return errSecSuccess
        }
        var query = query(account)
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil)
    }

    func update(account: String, data: Data) -> Int32 {
        if demo {
            Keychain.demoItem = data
            return errSecSuccess
        }
        return SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }

    func delete(account: String) -> Int32 {
        if demo { return errSecSuccess }
        return SecItemDelete(query(account) as CFDictionary)
    }
}

/// The settings' write queue: one serial `DispatchQueue`.
private struct SerialSettingsWrites: SettingsWriteQueue {
    let queue: DispatchQueue

    func async(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }
}
