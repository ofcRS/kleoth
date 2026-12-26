import Foundation

/// The level of one side of a call, read ten times a second while its page can be seen.
public struct CallLevels: Sendable, Equatable {
    /// How many bars there are, and how many quiet readings in a row are silence (60 s).
    public static let shown = 90, silence = 600
    public static let readingsPerSecond = 10
    /// −80 dBFS. A quiet room is louder, a muted or lost microphone isn't.
    static let quiet = 0.0001

    /// 0…1, newest last.
    public private(set) var bars = [Double](repeating: 0, count: shown)
    private var last = -1.0, repeats = 0, quietReadings = 0
    /// Readings since the last sound; nil: none was seen.
    private var sinceSound: Int?

    public init() {}

    /// The meter's raw level. It keeps the last buffer's when no new one comes, so one that stands still for a second is no sound.
    public mutating func add(_ level: Double) {
        repeats = level == last ? repeats + 1 : 1
        last = level
        let isSound = level.isFinite && level > Self.quiet && repeats < Self.readingsPerSecond
        quietReadings = isSound ? 0 : quietReadings + 1
        sinceSound = isSound ? 0 : sinceSound.map { $0 + 1 }
        bars.removeFirst()
        bars.append(isSound ? PillGeometry.normalizedLevel(rms: Float(level)) : 0)
    }

    /// The page can't be seen: nothing is known of that time.
    public mutating func pause() {
        quietReadings = 0
        sinceSound = nil
    }

    /// In the last second.
    public var hasSound: Bool { sinceSound.map { $0 < Self.readingsPerSecond } ?? false }
    public var isSilent: Bool { quietReadings >= Self.silence }
}
