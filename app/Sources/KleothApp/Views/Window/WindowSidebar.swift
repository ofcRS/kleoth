import KleothCore
import SwiftUI

struct WindowSidebar: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var screenRecording: ScreenRecordingController
    @ObservedObject private var main = MainWindow.shared

    var body: some View {
        let all = main.all, waiting = all.filter { !$0.isTranscribed }.count, repeating = MeetingList.repeating(all)
        List(selection: Binding(get: { main.section }, set: { if let section = $0 { main.enter(section) } })) {
            Section(WindowText.library) {
                row(WindowText.meetings, "person.2", all.count, .meetings)
                row(WindowText.dictations, "mic", main.dictations?.count ?? 0, .dictations)
                row(WindowText.screenRecordings, "rectangle.dashed.badge.record", screenRecording.recordings.count, .screenRecordings)
            }
            if waiting > 0 {
                Section(WindowText.unfinished) { row(WindowText.notTranscribed, "waveform", waiting, .notTranscribed) }
            }
            if !repeating.isEmpty {
                Section(WindowText.repeating) {
                    ForEach(repeating) { row($0.title, "repeat", $0.count, .repeating($0.id)).help($0.title) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ symbol: String, _ count: Int, _ section: WindowSection) -> some View {
        Label(title, systemImage: symbol)
            .lineLimit(1)
            .badge(count)
            .tag(section)
    }
}
