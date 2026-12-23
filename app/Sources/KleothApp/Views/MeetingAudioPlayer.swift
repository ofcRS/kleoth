import KleothCore
import SwiftUI

/// The player at the top of today's meeting page: play/pause, a slider, elapsed
/// and remaining time. `MeetingPlayerBar` takes its place.
struct MeetingAudioPlayer: View {
    let url: URL
    /// `RecordingController.contentRevision`: on a bump the player reloads its
    /// file IF the one on disk was replaced (the launch repair renames a
    /// rebuilt `meeting.m4a` over it); otherwise nothing, so playback of any
    /// other meeting goes on. A page that mounts later loads the new file in
    /// `onAppear` — `onChange` never fires for the value a view mounts with.
    var revision: Int = 0

    @StateObject private var player = MeetingPlayer()

    var body: some View {
        Transport(player: player, clock: player.clock)
            .onAppear { player.load(url) }
            .onDisappear { player.stop() }
            .onChange(of: url) { _, newURL in player.load(newURL) }
            .onChange(of: revision) { _, _ in player.reloadIfReplaced() }
    }

    private struct Transport: View {
        @ObservedObject var player: MeetingPlayer
        @ObservedObject var clock: PlayerClock

        var body: some View {
            HStack(spacing: KleothMetrics.spacingM) {
                Button(action: player.toggle) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!player.isLoaded)
                .help(player.isPlaying ? "Pause" : "Play the meeting audio")
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                Text(ClockTime.text(clock.seconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .leading)

                Slider(
                    value: Binding(get: { clock.seconds }, set: { player.seek(to: $0) }),
                    in: 0...max(player.duration, 0.01),
                    onEditingChanged: { player.isScrubbing = $0 }
                )
                .controlSize(.small)
                .disabled(!player.isLoaded)
                .accessibilityLabel("Playback position")

                Text("-" + ClockTime.text(max(player.duration - clock.seconds, 0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            .kleothCard(padding: KleothMetrics.spacingS)
        }
    }
}
