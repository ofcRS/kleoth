import Foundation

/// The one notice the menu bar window shows. The order of the cases is the order they are shown in.
public enum MenuNotice: Sendable, Hashable, CaseIterable {
    /// `canAsk` false: they are broken, and there is nothing to ask macOS for.
    case settingsUnreadable(canAsk: Bool)
    case settingNotSaved
    case meetingElsewhere
    case accessibility
    case pillHidden(until: Date)
    case calendar
    /// `waits`: it is loaded and installs when the work in flight has ended.
    case update(version: String, waits: Bool)

    public static let allCases: [MenuNotice] = [
        .settingsUnreadable(canAsk: true), .settingNotSaved, .meetingElsewhere, .accessibility, .pillHidden(until: .distantFuture), .calendar,
        .update(version: "", waits: false),
    ]

    public struct Facts: Sendable, Equatable {
        public var settingsUnreadable = false
        public var canAskForSettings = true
        public var settingNotSaved = false
        public var meetingElsewhere = false
        public var needsAccessibility = false
        public var pillHiddenUntil: Date?
        public var suggestsCalendar = false
        public var waitingUpdate: String?
        public var availableUpdate: String?
        /// A meeting or the screen.
        public var isRecording = false

        public init() {}
    }

    /// `closed`: those the user put away with ✕. What changed since (another time, another version) is another notice.
    /// During a recording only the update that waits for its end: the others ask for something, and the screen may be shared.
    public static func first(_ facts: Facts, closed: Set<MenuNotice> = []) -> MenuNotice? {
        let update = facts.waitingUpdate.map { MenuNotice.update(version: $0, waits: true) }
            ?? facts.availableUpdate.map { MenuNotice.update(version: $0, waits: false) }
        if facts.isRecording {
            guard facts.waitingUpdate != nil else { return nil }
            return update.flatMap { closed.contains($0) ? nil : $0 }
        }
        let all: [MenuNotice?] = [
            facts.settingsUnreadable ? .settingsUnreadable(canAsk: facts.canAskForSettings) : nil,
            facts.settingNotSaved ? .settingNotSaved : nil,
            facts.meetingElsewhere ? .meetingElsewhere : nil,
            facts.needsAccessibility ? .accessibility : nil,
            facts.pillHiddenUntil.map(MenuNotice.pillHidden),
            facts.suggestsCalendar ? .calendar : nil,
            update,
        ]
        return all.compactMap { $0 }.first { !($0.canBeClosed && closed.contains($0)) }
    }

    /// Has ✕, until Kleoth quits. The rest go when they are answered or fixed.
    public var canBeClosed: Bool {
        switch self {
        case .settingsUnreadable(let canAsk): !canAsk
        case .accessibility, .pillHidden, .update: true
        case .settingNotSaved, .meetingElsewhere, .calendar: false
        }
    }
}
