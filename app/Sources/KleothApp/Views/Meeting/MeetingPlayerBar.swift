import KleothCore
import SwiftUI

/// The player over the bottom of the meeting page. The only view there that
/// watches the clock.
struct MeetingPlayerBar: View {
    @ObservedObject private var player: MeetingPlayer
    @ObservedObject private var clock: PlayerClock
    private let isNarrow: Bool
    private let toggle: () -> Void
    private let onPress: () -> Void

    /// `toggle`: Play and Pause, the page's, which may start to follow. `onPress`: any click in the bar, so the page
    /// can take the keys.
    init(player: MeetingPlayer, isNarrow: Bool, toggle: @escaping () -> Void, onPress: @escaping () -> Void) {
        self.player = player
        clock = player.clock
        self.isNarrow = isNarrow
        self.toggle = toggle
        self.onPress = onPress
    }

    var body: some View {
        HStack(spacing: KleothMetrics.spacingS) {
            button(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", size: 17, action: toggle)
            if !isNarrow {
                button("gobackward.15", "Back 15 seconds", size: 15) { player.skip(-15) }
            }
            time(clock.seconds, alignment: .trailing)
            Slider(value: Binding(get: { clock.seconds }, set: { player.seek(to: $0) }), in: 0...max(player.duration, 0.01)) { isDragged in
                player.isScrubbing = isDragged
                if isDragged { onPress() }
            }
            .controlSize(.small)
            .accessibilityLabel("Playback position")
            .accessibilityValue(ClockTime.spoken(clock.seconds))
            time(player.duration, alignment: .leading)
        }
        .padding(.leading, KleothMetrics.spacingM)
        .padding(.trailing, KleothMetrics.spacingL)
        .frame(height: MeetingPageMetrics.playerHeight)
        .modifier(PlayerGlass())
        .disabled(!player.isLoaded)
    }

    private func button(_ symbol: String, _ name: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            action()
            onPress()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(name)
        .accessibilityLabel(name)
    }

    /// As wide as the length, so the slider doesn't move while it plays.
    private func time(_ seconds: Double, alignment: Alignment) -> some View {
        Text(ClockTime.text(player.duration))
            .hidden()
            .overlay(alignment: alignment) { Text(ClockTime.text(seconds)).fixedSize() }
            .font(KleothFont.small.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// Glass on macOS 26, the material of a bar before.
private struct PlayerGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: KleothMetrics.hairline))
        }
    }
}
