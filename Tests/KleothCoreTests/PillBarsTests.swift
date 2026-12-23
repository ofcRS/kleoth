import Foundation
import Testing
@testable import KleothCore

/// The listening bars of the pill, with and without Reduce Motion.
@Suite struct PillBarsTests {
    let count = 14

    @Test func withReduceMotionTheBarsFollowTheVoice() {
        for index in 0..<count {
            let quiet = PillBars.listening(index, of: count, level: 0, time: nil)
            let loud = PillBars.listening(index, of: count, level: 1, time: nil)
            #expect(quiet < 0.2)          // 0.9.0 drew silence and speech alike, at up to 0.45
            #expect(loud > quiet + 0.2)
        }
        #expect(PillBars.listening(7, of: count, level: 0.3, time: nil) < PillBars.listening(7, of: count, level: 0.6, time: nil))
    }

    @Test func aBadLevelIsSilence() {
        for level in [Double.nan, .infinity, -1] {
            #expect(PillBars.listening(3, of: count, level: level, time: nil) == PillBars.listening(3, of: count, level: 0, time: nil))
        }
        #expect(PillBars.listening(3, of: count, level: 9, time: nil) <= 1)
    }

    @Test func fullMotionIsWhatItWas() {
        // The formula of `DictationPillView` at 0.9.0, written out.
        for (index, level, time) in [(0, 0.0, 0.0), (6, 0.5, 1.7), (13, 1.0, 42.25)] {
            let x = (Double(index) - 6.5) / 7
            let weight = 0.35 + 0.65 * exp(-2.2 * x * x)
            let drift = 0.5 + 0.5 * sin(time * 2.1 + Double(index) * 0.8) * sin(time * 0.9 + Double(index) * 0.35)
            let floor = 0.06 + 0.10 * drift
            let expected = floor + (1 - floor) * level * weight * (0.8 + 0.2 * drift)
            #expect(abs(PillBars.listening(index, of: 14, level: level, time: time) - expected) < 1e-9)
        }
    }
}
