import Foundation

/// Whether a feature behind a switch can work (design
/// `docs/plans/2026-12-08-connect-ai.md` §2): no half-on switches. An
/// after-meeting action (`AfterMeetingSetup`) and Check that
/// (`LiveCheckSettings.readiness`) both answer with it, and Settings' Overview
/// shows it.
public enum FeatureReadiness: Sendable, Equatable {
    /// Its switch is off.
    case off
    /// On, with everything it needs.
    case ready
    /// On, but something it needs is missing or can never work ("Needs a
    /// folder"): it runs as if off — nothing recorded, nothing failed, no
    /// mark, no message during a meeting — and Settings and the Overview say
    /// what it needs.
    case needs(String)

    public var isReady: Bool { self == .ready }

    /// The short hint Settings shows next to the switch; nil when none.
    public var hint: String? {
        if case .needs(let hint) = self { return hint }
        return nil
    }
}
