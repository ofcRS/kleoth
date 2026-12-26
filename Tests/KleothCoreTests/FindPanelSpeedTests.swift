import Foundation
import Testing
@testable import KleothCore

/// What a typed letter costs the main thread. Only on request, in a release build:
/// `KLEOTH_FIND_SPEED=1 swift test -c release --filter FindPanelSpeedTests`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KLEOTH_FIND_SPEED"] != nil)) struct FindPanelSpeedTests {
    @Test(arguments: [1_000, 5_000]) func aLetter(dictations: Int) async throws {
        let words = "the harbour office wants new dates in writing and линза приезжает в четверг утром so keep the pier free until noon".split(separator: " ")
        func text(_ number: Int, _ count: Int) -> String { (0..<count).map { String(words[(number * 7 + $0 * 5) % words.count]) }.joined(separator: " ") }
        let facts = FindPanelState.Facts(
            meetings: (0..<1_000).map { ListedMeeting(id: "id\($0)", folder: "meeting-\($0)", title: text($0, 6), started: Date(timeIntervalSince1970: Double($0)), day: "2026-01-01", isTranscribed: true, isWorking: false, facts: nil) },
            dictations: (0..<dictations).map { DictationLogEntry(id: "d\($0)", timestamp: "2026-12-22T10:52:00Z", appName: "Notes", rawText: text($0, 60), polishedText: text($0 + 1, 60)) },
            recordings: (0..<50).map { number in
                ScreenRecordingItem(url: URL(fileURLWithPath: "/r/\(number).mp4"), recordedAt: Date(), sizeBytes: 1, record: ScreenRecordingRecord(
                    title: "Demo", words: text(number, 600).split(separator: " ").map { RecordingWord(text: String($0), start: 0, end: 1) }))
            })
        let clock = ContinuousClock(), empty = MeetingSearchGroups(groups: [], withEveryTerm: [])
        let lists = FindPanelLists()
        var panel = FindPanelState(), main: [Double] = [], beside: [Double] = []
        panel.update(facts)
        // The first search of a process loads tables.
        if let found = await lists.find("pier", in: facts.dictations, facts.recordings), panel.type("pier") { panel.listed(found, for: "pier") }
        for word in ["harbour offices", "zebrafinches", "четверг утром"] {
            for length in 1...word.count {
                let typed = String(word.prefix(length))
                var began = clock.now
                _ = panel.type(typed)
                var took = clock.now - began
                began = clock.now
                let found = await lists.find(panel.words, in: facts.dictations, facts.recordings)
                beside.append((clock.now - began) / .milliseconds(1))
                began = clock.now
                if let found { panel.listed(found, for: panel.words) }
                panel.answered(empty, for: panel.words)
                took += clock.now - began
                main.append(took / .milliseconds(1))
            }
        }
        main.sort()
        beside.sort()
        print("\(dictations) dictations: median \(main[main.count / 2]) ms, longest \(main.last!) ms on the main thread per letter; beside it median \(beside[beside.count / 2]) ms, longest \(beside.last!) ms")
        #expect(main.last! < 5)
    }
}
