import Testing
@testable import KleothCore

@Suite struct ClockTimeTests {
    @Test func aPlaceInTheSoundIsSpoken() {
        #expect([0, 1, 60, 245.9, 3600, 3725].map(ClockTime.spoken) ==
            ["0 seconds", "1 second", "1 minute", "4 minutes 5 seconds", "1 hour", "1 hour 2 minutes 5 seconds"])
        #expect(ClockTime.spoken(-3) == "0 seconds" && ClockTime.spoken(.nan) == "0 seconds")
    }

    @Test func timesHaveOneFormat() {
        #expect([0, 65, 599.9, 3725, 36_000].map(ClockTime.text) == ["0:00", "1:05", "9:59", "1:02:05", "10:00:00"])
        #expect(ClockTime.text(-3) == "0:00" && ClockTime.text(.nan) == "0:00")
        #expect(ClockTime.text(.infinity) == "0:00" && ClockTime.text(1e300) == "0:00")
    }

    @Test func lengthsHaveOneFormat() {
        #expect([0, 47, 59.6, 63, 3599, 3599.6, 4200, 36_120].map(LengthText.text)
            == ["0s", "47s", "1m 00s", "1m 03s", "59m 59s", "1h 00m", "1h 10m", "10h 02m"])
        #expect(LengthText.text(-3) == "0s" && LengthText.text(.nan) == "0s" && LengthText.text(1e300) == "0s")
    }
}
