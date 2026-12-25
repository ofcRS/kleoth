import Foundation
import Testing
@testable import KleothCore

@Suite struct ScreenRecordingListingTests {
    @Test func inTheTitleAndInTheTranscript() {
        func item(_ name: String, _ title: String?, _ words: [String] = []) -> ScreenRecordingItem {
            ScreenRecordingItem(url: URL(fileURLWithPath: "/r/\(name).mp4"), recordedAt: Date(), sizeBytes: 1, record: ScreenRecordingRecord(
                title: title, words: words.map { RecordingWord(text: $0, start: 0, end: 1) }))
        }
        let items = [item("a", "Harbour map"), item("b", "Demo", ["the", "Harbour", "map"]), item("harbour", nil), item("d", "Yard")]
        func found(_ text: String) -> [String] { ScreenRecordingListing.matching(items, text).map { $0.url.deletingPathExtension().lastPathComponent } }
        #expect(found("harbour") == ["a", "b", "harbour"])
        #expect(found("harbour map") == ["a", "b"])
        #expect(found(" ").count == 4 && found("pier").isEmpty)
    }
}
