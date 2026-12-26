import Foundation

/// Dictate in the menu bar window: the words belong in the app that was in front, so the start waits until that one is there again.
public enum EarlierApp {
    /// How often to look, and when to start all the same.
    public static let step: TimeInterval = 0.02, longest: TimeInterval = 0.5

    public static func isReady(menuIsOpen: Bool, kleothIsInFront: Bool, waited: TimeInterval) -> Bool {
        waited >= longest || (!menuIsOpen && !kleothIsInFront)
    }
}
