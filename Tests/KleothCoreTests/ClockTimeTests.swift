import Testing
@testable import KleothCore

@Suite struct ClockTimeTests {
    @Test func timesHaveOneFormat() {
        #expect([0, 65, 599.9, 3725, 36_000].map(ClockTime.text) == ["0:00", "1:05", "9:59", "1:02:05", "10:00:00"])
        #expect(ClockTime.text(-3) == "0:00" && ClockTime.text(.nan) == "0:00")
        #expect(ClockTime.text(.infinity) == "0:00" && ClockTime.text(1e300) == "0:00")
    }
}
