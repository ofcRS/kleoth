import Testing
@testable import KleothCore

/// Status words must reach 4.5:1 on the app's window, card and form greys.
@Suite struct StatusShadeTests {
    @Test func statusWordsReachFourAndAHalf() {
        func grey(_ v: Double) -> StatusShade { StatusShade(red: v / 255, green: v / 255, blue: v / 255) }
        for background in [255.0, 246, 236].map(grey) {
            #expect(StatusShade.failureLight.contrast(with: background) >= 4.5)
            #expect(StatusShade.pendingLight.contrast(with: background) >= 4.5)
        }
        for background in [30.0, 40, 50].map(grey) {
            #expect(StatusShade.failureDark.contrast(with: background) >= 4.5)
            #expect(StatusShade.pendingDark.contrast(with: background) >= 4.5)
        }
        #expect(abs(grey(0).contrast(with: grey(255)) - 21) < 0.01)
    }
}
