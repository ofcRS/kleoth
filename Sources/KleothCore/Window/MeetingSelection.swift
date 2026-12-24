/// The meetings selected in the window's list. Only a click, a key, a link, a section or the filter changes it; a reload
/// takes out what is gone. All lists are newest first.
public struct MeetingSelection: Sendable, Equatable {
    public private(set) var ids: Set<String> = []
    /// Emptied by the user: nothing is chosen for them then.
    private var isCleared = false

    public init() {}

    /// What the List wrote after a click or a key. It also writes an empty selection when the selected row disappears:
    /// that is ignored.
    public mutating func pick(_ ids: Set<String>, shown: [String]) {
        if ids.isEmpty, self.ids.isDisjoint(with: shown) { return }
        self.ids = ids
        isCleared = ids.isEmpty
    }

    /// A link, also before the list was read.
    public mutating func open(_ id: String) {
        ids = [id]
        isCleared = false
    }

    public mutating func reload(all: [String], shown: [String]) {
        ids.formIntersection(all)
        guard ids.isEmpty, !isCleared, let newest = shown.first ?? all.first else { return }
        ids = [newest]
    }

    /// A section or the filter was chosen. Nothing in it, or not known yet: the page stays.
    public mutating func enter(shown: [String]) {
        let inside = ids.intersection(shown)
        if !inside.isEmpty {
            ids = inside
        } else if let newest = shown.first {
            open(newest)
        }
    }
}
