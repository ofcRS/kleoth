import Foundation

/// Record Meeting comes to where Stop was in the menu bar window: a start right after Stop there is the second click on Stop.
public enum AfterStop {
    public static let pause: TimeInterval = 1

    /// `sinceStop`: seconds; nil if nothing was stopped there.
    public static func startCounts(sinceStop: TimeInterval?) -> Bool { sinceStop.map { $0 >= pause } ?? true }
}
