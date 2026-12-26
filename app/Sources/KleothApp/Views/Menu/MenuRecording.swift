import KleothCore
import SwiftUI

/// The meeting that records.
struct MenuMeeting: View {
    @ObservedObject private var live = LiveCalls.shared
    let since: Date?
    let stop: () -> Void

    var body: some View {
        MenuRecording(title: live.current?.title, line: live.current?.shortLine, since: since, stopLabel: MeetingText.stopRecording, stop: stop)
    }
}

/// The screen that records.
struct MenuScreen: View {
    let since: Date?
    let stop: () -> Void

    var body: some View {
        MenuRecording(title: MenuText.recordingScreen, line: nil, since: since, stopLabel: MenuText.stopScreen, stop: stop)
    }
}

/// The time and Stop, and under them what records.
private struct MenuRecording: View {
    @ObservedObject private var model = MenuModel.shared
    let title: String?, line: String?
    let since: Date?
    let stopLabel: String
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingXS) {
            HStack(spacing: KleothMetrics.spacingS) {
                Circle()
                    .fill(KleothPalette.recordingTint)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                if let since { ElapsedClock(since: since, isRunning: model.isOpen).font(.system(size: 28, weight: .semibold)) }
                Spacer(minLength: 0)
                Button(action: stop) { Label(MenuText.stop, systemImage: "stop.fill") }
                    .kleothProminentButton()
                    .tint(KleothPalette.recordingTint)
                    .controlSize(.large)
                    .accessibilityLabel(stopLabel)
            }
            if let title { Text(title).font(.headline).lineLimit(2) }
            if let line { Text(line).font(KleothFont.small).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Counts the seconds since the start.
struct ElapsedClock: View {
    /// How often one was drawn. Read by the demo's checks.
    @MainActor static var ticks = 0
    let since: Date
    var isRunning = true

    var body: some View {
        if isRunning {
            TimelineView(.periodic(from: since, by: 1)) { context in
                let _ = Self.ticks += 1
                text(context.date)
            }
        } else {
            text(Date())
        }
    }

    private func text(_ now: Date) -> some View {
        Text(ElapsedFormatter.string(seconds: max(0, Int(now.timeIntervalSince(since)))))
            .monospacedDigit()
            .fixedSize()
    }
}
