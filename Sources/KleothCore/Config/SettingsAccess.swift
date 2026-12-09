import Foundation

// The app keeps every setting in ONE Keychain item (service `dev.kleoth`,
// account `settings`, a JSON object of strings). A self-signed build has no
// Team ID, so the item trusts only the exact build that last read it: every
// update shows a macOS "allow access" prompt on the first read, and a
// cancelled or denied prompt makes the read fail (design
// `docs/plans/2026-12-09-settings-unavailable.md`).
//
// These are the pure decisions around that item, so they can be tested
// without a Keychain: what a read's status means, when a write may go
// through, when to read again, what first-run facts a read decides, and what
// the app runs on until it can read. The app's `Keychain` and
// `SettingsAccess` do the I/O.

/// `OSStatus` codes the settings read meets (Security's values, repeated here
/// so KleothCore needs no Security import).
public enum SettingsKeychainStatus {
    public static let success: Int32 = 0
    /// `errSecItemNotFound`: no item at all, the one "absent" answer.
    public static let itemNotFound: Int32 = -25300
    /// `userCanceledErr`: the prompt was cancelled, or Deny was clicked.
    public static let userCanceled: Int32 = -128
    /// `errSecInteractionNotAllowed`: no prompt could be shown (asleep, locked, before login UI).
    public static let interactionNotAllowed: Int32 = -25308
    /// `errSecAuthFailed`: access was refused.
    public static let authFailed: Int32 = -25293
    /// `errAuthorizationInternal`: the prompt was torn down (the Mac went to sleep under it).
    public static let authorizationInternal: Int32 = -60008
    /// `errSecDecode`: the item was read but is not the settings' JSON.
    public static let decode: Int32 = -26275
    /// `errSecDuplicateItem`: an add found the item already there.
    public static let duplicateItem: Int32 = -25299


    /// The line Settings and the popover show after a write the Keychain
    /// refused (the change is in memory, not in the item).
    public static func writeFailureMessage(_ status: Int32) -> String {
        let cause: String
        switch status {
        case interactionNotAllowed: cause = "the Keychain is locked"
        case userCanceled: cause = "the Keychain prompt was cancelled"
        case authFailed: cause = "macOS refused access"
        default: cause = "Keychain error \(status)"
        }
        return "Your last change wasn't saved (\(cause))."
    }

    /// Whether reading again can change the answer. An item that can't be
    /// decoded stays so however often it is read: no Allow Access, no retry.
    public static func canAskAgain(_ status: Int32) -> Bool {
        status != decode
    }

    /// Whether the user answered the prompt themselves (Deny or Cancel): only
    /// they ask again, from Allow Access — never a wake, unlock or click.
    public static func isUsersAnswer(_ status: Int32) -> Bool {
        status == userCanceled
    }

    /// Plain words for a status, for the Settings caption and the log.
    public static func describe(_ status: Int32) -> String {
        switch status {
        case userCanceled: return "The macOS prompt was cancelled or denied."
        case interactionNotAllowed: return "macOS couldn't show its prompt (the Mac was asleep or locked)."
        case authFailed: return "macOS refused access."
        case authorizationInternal: return "The macOS prompt was interrupted."
        case decode: return "The stored settings couldn't be decoded."
        default: return "Keychain error \(status)."
        }
    }
}

/// What one read of the settings item came to.
public enum SettingsReadOutcome: Equatable, Sendable {
    /// The item was read and decoded: these are the stored values.
    case loaded([String: String])
    /// There is no item (`errSecItemNotFound`): a true first run, or an
    /// install from before the one-item layout (the legacy migration runs).
    case missing
    /// The item could not be read. NEVER "no value": nothing may be written,
    /// and nothing decided from it.
    case unavailable(status: Int32)

    /// The outcome of `SecItemCopyMatching` for the item: its status, and the
    /// data it returned. Only `errSecItemNotFound` is absent; every other
    /// failure, and data that is not a JSON object of strings, is unavailable
    /// (an item Kleoth can't decode is never rebuilt over).
    public static func classify(status: Int32, data: Data?) -> SettingsReadOutcome {
        switch status {
        case SettingsKeychainStatus.success:
            guard let data,
                  let values = try? JSONDecoder().decode([String: String].self, from: data)
            else { return .unavailable(status: SettingsKeychainStatus.decode) }
            return .loaded(values)
        case SettingsKeychainStatus.itemNotFound:
            return .missing
        default:
            return .unavailable(status: status)
        }
    }
}

/// One legacy per-value item, as read for the one-time migration.
public enum SettingsLegacyRead: Equatable, Sendable {
    case value(String)
    case absent
    case unavailable(status: Int32)
}

/// The one-time migration from one Keychain item per value (before the one
/// settings item) — run only when the settings item is missing.
public enum SettingsLegacyMigration {
    public enum Plan: Equatable, Sendable {
        /// Write `values` as the settings item, then delete the items in
        /// `delete` (the ones that were read).
        case migrate(values: [String: String], delete: [String])
        /// A legacy item could not be read: nothing is written or deleted,
        /// and the settings are unavailable until a read gets through.
        case unavailable(status: Int32)
    }

    public static func plan(_ reads: [(account: String, read: SettingsLegacyRead)]) -> Plan {
        var values: [String: String] = [:]
        var read: [String] = []
        for (account, result) in reads {
            switch result {
            case .value(let value):
                values[account] = value
                read.append(account)
            case .absent:
                continue
            case .unavailable(let status):
                return .unavailable(status: status)
            }
        }
        return .migrate(values: values, delete: read)
    }
}

/// Whether the app can use its settings right now.
public enum SettingsAvailability: Equatable, Sendable {
    /// The first read is in flight (a macOS prompt may be waiting for an answer).
    case loading
    /// Read (or created on a first run): the values are the user's.
    case available
    /// The last read failed with this status.
    case unavailable(status: Int32)

    public var isAvailable: Bool { self == .available }
}

/// The one rule for writes to the settings item.
public enum SettingsWriteGate {
    /// Whether a write — a set or a delete, of one key or many — may reach
    /// the item. Only after a read got through: a write made from what the
    /// app showed while it could not read would replace the user's values
    /// with defaults.
    public static func allows(_ availability: SettingsAvailability) -> Bool {
        availability.isAvailable
    }

    /// The stored values after one write. An empty value deletes the key
    /// (the item's long-standing "clear this field" rule).
    public static func applying(_ value: String, for account: String, to values: [String: String]) -> [String: String] {
        var next = values
        if value.isEmpty {
            next.removeValue(forKey: account)
        } else {
            next[account] = value
        }
        return next
    }
}

/// When to read the settings item again.
public enum SettingsReadRetry {
    public enum Trigger: String, Sendable {
        /// The launch's first read.
        case launch
        /// "Allow Access…" in Settings or the menu.
        case button
        /// The Mac woke (a prompt torn down by sleep is the usual cause).
        case wake
        /// Kleoth became the active app.
        case becameActive
    }

    /// After a read ends, becoming active does not read again for this long:
    /// the prompt closing makes Kleoth active again.
    public static let quietSeconds: TimeInterval = 30

    /// - An item that can't be decoded is never read again (nothing changes it).
    /// - After Deny (`userCanceled`), only the button reads again: the user
    ///   said no, and a wake, unlock or click must not ask the same thing.
    /// - Any other failure (a prompt torn down by sleep, one that could not
    ///   be shown) is read again on wake and unlock, and on becoming active
    ///   once `quietSeconds` have passed.
    public static func shouldRead(
        _ trigger: Trigger,
        availability: SettingsAvailability,
        isReading: Bool,
        lastAttemptEnded: Date?,
        now: Date
    ) -> Bool {
        // One read at a time; once read, never again this launch.
        guard !isReading, !availability.isAvailable else { return false }
        if trigger == .launch {
            return availability == .loading && lastAttemptEnded == nil
        }
        guard case .unavailable(let status) = availability,
              SettingsKeychainStatus.canAskAgain(status) else { return false }
        switch trigger {
        case .launch:
            return false
        case .button:
            return true
        case .wake:
            return !SettingsKeychainStatus.isUsersAnswer(status)
        case .becameActive:
            guard !SettingsKeychainStatus.isUsersAnswer(status) else { return false }
            guard let lastAttemptEnded else { return true }
            return now.timeIntervalSince(lastAttemptEnded) >= quietSeconds
        }
    }
}

/// The first-run facts a read decides: whether recording consent was given
/// and whether the welcome window opens.
public struct SettingsFirstRun: Equatable, Sendable {
    public var consentAcknowledged: Bool
    public var needsOnboarding: Bool
    /// Consent was given this launch before the settings could be read (the
    /// "Before you record" window), and the item does not hold it yet: it is
    /// saved now, once a write can go through.
    public var savesConsent: Bool

    public init(consentAcknowledged: Bool, needsOnboarding: Bool, savesConsent: Bool) {
        self.consentAcknowledged = consentAcknowledged
        self.needsOnboarding = needsOnboarding
        self.savesConsent = savesConsent
    }

    /// nil until the settings are available: a failed read decides nothing,
    /// so an update's denied prompt never reopens the welcome window or asks
    /// a long-time user to consent as if new. `simulating` is
    /// `-KleothSimulateFirstRun YES`: both facts read as not done, and the
    /// welcome window still waits for the read (it saves what it is given).
    public static func decide(
        availability: SettingsAvailability,
        storedConsent: String?,
        storedOnboarding: String?,
        simulating: Bool,
        acknowledgedThisSession: Bool
    ) -> SettingsFirstRun? {
        guard availability.isAvailable else { return nil }
        let stored = !simulating && storedConsent == "true"
        let consent = stored || acknowledgedThisSession
        // Onboard only a fresh install: one that has consented (stored, or
        // just now) has been through the app, as has one with the flag.
        let onboarding = simulating || (storedOnboarding != "true" && !consent)
        return SettingsFirstRun(
            consentAcknowledged: consent,
            needsOnboarding: onboarding,
            savesConsent: acknowledgedThisSession && storedConsent != "true"
        )
    }
}

public extension Settings {
    /// What the app runs on while its settings can't be read (loading or
    /// unavailable): `config.json`'s values, with every feature that starts
    /// on its own OFF — the stored item may say off, and it wins over
    /// `config.json` — and the meetings folder last seen (`outputDir`), so a
    /// meeting recorded meanwhile lands where the user looks for it.
    func withholdingStoredOptIns(outputDir lastSeen: URL?) -> Settings {
        var withheld = self
        if let lastSeen { withheld.outputDir = lastSeen }
        withheld.autoTranscribe = false
        withheld.dictationEnabled = false
        withheld.meetingDetection = false
        withheld.coverSettings = CoverSettings()
        withheld.liveCheck = LiveCheckSettings()
        withheld.personalContext = false
        withheld.afterMeeting = AfterMeetingSettings()
        return withheld
    }
}
