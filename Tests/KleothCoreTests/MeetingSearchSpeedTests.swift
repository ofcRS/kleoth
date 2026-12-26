import Foundation
@testable import KleothCore
import Testing

/// Only with `KLEOTH_SEARCH_LIBRARY`, the folder `make-search-library.ts` made, and in a release build.
struct MeetingSearchSpeedTests {
    static let library = ProcessInfo.processInfo.environment["KLEOTH_SEARCH_LIBRARY"]

    @Test(.enabled(if: library != nil))
    func findAnswersInTime() throws {
        let root = URL(fileURLWithPath: try #require(Self.library))
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-search-speed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let index = MeetingSearchIndex(library: MeetingLibrary(root: root), cacheDirectory: cache)
        _ = index.search("release", groups: FindPanelState.asks)
        // Rare, two words, a phrase, nothing, in every meeting, three common ones, a beginning.
        for words in ["слотов", "бюджет запуска", "\"бюджет запуска\"", "zebrafinch", "release", "задачи команда проверили", "lau"] {
            let times = (0..<9).map { _ in
                let began = Date()
                _ = index.search(words, groups: FindPanelState.asks)
                return Date().timeIntervalSince(began)
            }.sorted()
            print("\(words): \(Int(times[4] * 1_000)) ms")
            #expect(times[4] < 0.3, "\(words)")
        }
    }
}
