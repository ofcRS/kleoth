/// What a Settings sheet holds while it is open: the values it opened with and
/// the ones being edited. Cancel forgets it; Save and Turn On write `changes`.
public struct SettingsSheetState<Draft: SettingsDraft>: Equatable, Sendable {
    /// The sheet was opened by a switch that lacks a value.
    public let turningOn: Bool
    public let loaded: Draft
    public var draft: Draft {
        didSet { if draft != oldValue { isEdited = true } }
    }
    private var isEdited = false

    public init(_ loaded: Draft, turningOn: Bool) {
        self.turningOn = turningOn
        self.loaded = loaded
        draft = loaded
    }

    public var changes: [SettingsChange] { draft.changes(since: loaded) }
    public var canSave: Bool { problem == nil }
    /// Why the button is off.
    public var problem: String? { draft.problem(turningOn: turningOn) }
    /// `problem` is a mistake, not a field nobody has filled in yet.
    public var isWrong: Bool { problem != nil && (isEdited || draft.problem(turningOn: false) != nil) }
}

/// The times a Settings picker offers.
public enum SettingsSeconds {
    /// With the stored one, which `config.json` can set to any number.
    public static func choices(_ offered: [Int], stored: Int) -> [Int] {
        offered.contains(stored) ? offered : (offered + [stored]).sorted()
    }

    public static func name(_ seconds: Int) -> String {
        guard seconds >= 60, seconds % 60 == 0 else { return "\(seconds) seconds" }
        return seconds == 60 ? "1 minute" : "\(seconds / 60) minutes"
    }
}
