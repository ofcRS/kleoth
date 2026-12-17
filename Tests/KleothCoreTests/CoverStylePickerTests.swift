import Testing
@testable import KleothCore

/// Which look a cover gets in Random (covers looks and rating design §2.1): a
/// pure function of what was drawn, what was rated and one number in 0..<1.
@Suite struct CoverStylePickerTests {
    private typealias Picker = CoverStylePicker

    /// Every look `unit` can reach, swept finely enough to see a 5 % share.
    private func reachable(
        recent: [CoverStyle] = [], replacing: CoverStyle? = nil, disliked: Set<CoverStyle> = [],
        stars: [CoverStyle: [Int]] = [:]
    ) -> Set<CoverStyle> {
        Set((0..<1_000).map {
            Picker.pick(recent: recent, replacing: replacing, disliked: disliked, stars: stars, unit: Double($0) / 1_000)
        })
    }

    @Test func withoutRatingsEveryLookIsEquallyLikely() {
        let shares = Picker.shares(of: CoverStyle.allCases, stars: [:])
        #expect(shares.count == 6)
        for share in shares { #expect(abs(share - 1.0 / 6) < 1e-12) }
        #expect(reachable() == Set(CoverStyle.allCases))
    }

    /// The unit walks the looks in their declared order, each over its share.
    @Test func theUnitPicksDeterministically() {
        for (index, style) in CoverStyle.allCases.enumerated() {
            let middle = (Double(index) + 0.5) / 6
            #expect(Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: middle) == style)
        }
        #expect(Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: 0) == .freeHand)
        #expect(Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: 0.999_999) == .brandWorld)
        // A source that breaks its 0..<1 promise still yields a look.
        #expect(Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: 1) == .brandWorld)
        #expect(Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: -3) == .freeHand)
        #expect(CoverStyle.allCases.contains(
            Picker.pick(recent: [], replacing: nil, disliked: [], stars: [:], unit: .nan)))
    }

    @Test func theLastTwoLooksAreLeftOut() {
        #expect(reachable(recent: [.filmPoster, .oneStory]) == [.freeHand, .oneSet, .oneSetWords, .brandWorld])
        // Only the last two: the third newest is back in the draw.
        #expect(reachable(recent: [.filmPoster, .oneSet, .freeHand]).contains(.freeHand))
    }

    @Test func theReplacedLookAndTheDislikedOnesAreLeftOut() {
        let left = reachable(recent: [.filmPoster, .oneStory], replacing: .freeHand, disliked: [.brandWorld])
        #expect(left == [.oneSet, .oneSetWords])
    }

    /// Nothing left: the last-two rule gives way first, then the disliked
    /// looks; the look being replaced never comes straight back.
    @Test func rulesGiveWayInOrderWhenNothingIsLeft() {
        let recentGivesWay = reachable(
            recent: [.filmPoster, .oneStory], replacing: .freeHand, disliked: [.brandWorld, .oneSetWords])
        #expect(recentGivesWay == [.filmPoster, .oneStory])

        let dislikedGivesWay = reachable(
            recent: [.filmPoster, .oneSet], replacing: .freeHand, disliked: Set(CoverStyle.allCases))
        #expect(dislikedGivesWay == Set(CoverStyle.allCases).subtracting([.freeHand]))
    }

    @Test func aWellRatedLookComesUpMoreOftenAndABadOneLess() {
        let stars: [CoverStyle: [Int]] = [.oneStory: [5, 5, 5, 5], .filmPoster: [1, 1, 1, 1]]
        let shares = Dictionary(uniqueKeysWithValues: zip(CoverStyle.allCases, Picker.shares(of: CoverStyle.allCases, stars: stars)))
        #expect(shares[.oneStory]! > shares[.freeHand]!)
        #expect(shares[.freeHand]! > shares[.filmPoster]!)
        #expect(abs(shares.values.reduce(0, +) - 1) < 1e-12)
    }

    /// One rating nudges; many decide.
    @Test func oneRatingNudges() {
        func share(_ stars: [Int]) -> Double {
            Picker.shares(of: CoverStyle.allCases, stars: [.oneStory: stars])[CoverStyle.allCases.firstIndex(of: .oneStory)!]
        }
        #expect(share([5]) < share([5, 5]))
        #expect(share([5, 5]) < share(Array(repeating: 5, count: 10)))
        #expect(abs(share([3, 3, 3]) - 1.0 / 6) < 1e-12)
        #expect(share([5]) < 0.27)
    }

    /// However bad its stars, a look keeps 5 %, and can still be reached.
    @Test func noLookDisappears() {
        var stars: [CoverStyle: [Int]] = [:]
        for style in CoverStyle.allCases { stars[style] = Array(repeating: style == .filmPoster ? 1 : 5, count: 200) }
        let shares = Picker.shares(of: CoverStyle.allCases, stars: stars)
        // The number itself, not the constant: a floor of 0 would meet that.
        #expect(shares.allSatisfy { $0 >= 0.05 })
        #expect(reachable(stars: stars).contains(.filmPoster))
    }

    /// One set and One set with words are one composition: as a neighbour, a
    /// replaced cover or a disliked one, either leaves out both (design §11).
    /// Their stars stay their own.
    @Test func theTwoSetsAreOneFamily() {
        #expect(reachable(recent: [.oneSet, .filmPoster]) == [.freeHand, .oneStory, .brandWorld])
        #expect(reachable(recent: [.oneSetWords]) == Set(CoverStyle.allCases).subtracting([.oneSet, .oneSetWords]))
        #expect(!reachable(replacing: .oneSet).contains(.oneSetWords))
        #expect(reachable(replacing: .oneSetWords).isDisjoint(with: [.oneSet, .oneSetWords]))
        #expect(!reachable(disliked: [.oneSetWords]).contains(.oneSet))
        #expect(CoverStyle.oneSetWords.family == .oneSet)
        #expect(CoverStyle.oneSet.family == .oneSet)
        #expect(CoverStyle.oneStory.family == .oneStory)
    }
}
