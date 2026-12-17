import Foundation

/// Random's choice of a look (covers looks and rating design §2.1): a pure
/// function of what was drawn, what the owner rated, and one number the
/// caller drew. It never reads a file or a clock, so a test can walk the
/// whole unit interval.
public enum CoverStylePicker {
    /// The least share a look in the draw can have, whatever its stars.
    public static let floor = 0.05
    /// How many of the newest covers' looks are left out.
    public static let recentCount = 2
    /// Imaginary 3-star ratings added to every look: one real rating nudges
    /// the weight, about ten decide it.
    static let priorRatings = 2.0
    static let neutralStars = 3.0

    /// The look for `unit` in 0..<1.
    ///
    /// `recent` is the looks of the covers drawn last, newest first (only the
    /// first `recentCount` count). `replacing` is the look of the cover a New
    /// Cover replaces, `disliked` the looks the owner disliked on the same
    /// meeting. `stars` is every rating there is, per look.
    public static func pick(
        recent: [CoverStyle], replacing: CoverStyle?, disliked: Set<CoverStyle>,
        stars: [CoverStyle: [Int]], unit: Double
    ) -> CoverStyle {
        let candidates = candidates(recent: recent, replacing: replacing, disliked: disliked)
        var left = unit.isFinite ? unit : 0
        for (style, share) in zip(candidates, shares(of: candidates, stars: stars)) {
            if left < share { return style }
            left -= share
        }
        return candidates[candidates.count - 1]
    }

    /// The looks in the draw, in `CoverStyle.allCases` order; never empty. The
    /// last-two rule gives way first, then the disliked looks; the replaced
    /// look stays out as long as there is another. Each rule leaves out a
    /// look's whole family: One set and One set with words are one picture
    /// but for the words (design §11).
    static func candidates(
        recent: [CoverStyle], replacing: CoverStyle?, disliked: Set<CoverStyle>
    ) -> [CoverStyle] {
        let replaced = Set([replacing].compactMap { $0?.family })
        let unliked = Set(disliked.map(\.family))
        let last = Set(recent.prefix(recentCount).map(\.family))
        for out in [replaced.union(unliked).union(last), replaced.union(unliked), replaced] {
            let left = CoverStyle.allCases.filter { !out.contains($0.family) }
            if !left.isEmpty { return left }
        }
        return CoverStyle.allCases
    }

    /// Each candidate's probability; they add up to 1. The weight is
    /// `2^(mean − 3)`, over the floor.
    static func shares(of candidates: [CoverStyle], stars: [CoverStyle: [Int]]) -> [Double] {
        let weights = candidates.map { style -> Double in
            let given = stars[style, default: []]
            let sum = neutralStars * priorRatings + Double(given.reduce(0, +))
            return pow(2, sum / (priorRatings + Double(given.count)) - neutralStars)
        }
        let total = weights.reduce(0, +)
        let free = 1 - floor * Double(candidates.count)
        return weights.map { floor + free * $0 / total }
    }
}
