import SwiftUI
import KleothCore

// MARK: - Liquid Glass adoption (macOS 26 "Tahoe"), gracefully degrading

extension View {
    /// The one main action of a page: the system's prominent button, a capsule on
    /// macOS 26. Not `.glassProminent`: its label takes on the tint (cyan on blue,
    /// pink on red) and is hard to read.
    @ViewBuilder func kleothProminentButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// Soft scroll-edge fade under the window/popover chrome on macOS 26; no-op
    /// on earlier systems. Content stays on standard materials, not glass.
    @ViewBuilder func kleothSoftScrollEdge() -> some View {
        if #available(macOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }

    /// A control pinned above a sidebar list. The macOS 26 sidebar is glass, and
    /// a bar material behind the control shows on it as a lighter box, so there
    /// the system hides the rows that scroll under it. Hard, not soft: a selected
    /// row under a soft edge puts blue behind the control's labels.
    @ViewBuilder func kleothSidebarHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
                .safeAreaBar(edge: .top, spacing: 0, content: header)
        } else {
            let header = header()
            safeAreaInset(edge: .top, spacing: 0) { header.background(.bar) }
        }
    }
}

// MARK: - Display formatting for meetings

enum MeetingFormat {
    /// "1m 03s" / "47s", or nil when unknown/zero.
    static func duration(_ secs: Double?) -> String? {
        guard let secs, secs > 0 else { return nil }
        let total = Int(secs.rounded())
        let minutes = total / 60
        let seconds = total % 60
        return minutes > 0 ? "\(minutes)m \(String(format: "%02d", seconds))s" : "\(seconds)s"
    }

    /// "214 MB" (file-style byte count), or nil when unknown/zero.
    static func fileSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// A short clock time ("5:26 PM") when the start instant is known.
    static func time(_ meeting: RecentMeeting) -> String? {
        guard let date = meeting.startedAt else { return nil }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    /// Relative day header: "Today", "Yesterday", else "Friday, May 30, 2026".
    static func dayLabel(_ meeting: RecentMeeting) -> String {
        let date = meeting.startedAt ?? parseDay(meeting.date)
        guard let date else { return meeting.date }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d, yyyy"
        return formatter.string(from: date)
    }

    private static func parseDay(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: string)
    }
}

// MARK: - Empty / unavailable state

/// Small stand-in for `ContentUnavailableView` (kept compatible across
/// toolchains): a centered illustration (or SF Symbol glyph), title, and message.
///
/// Pass an `illustration` to show a bundled brand tile; when it's missing (or
/// `nil`) it falls back to the `systemImage` SF Symbol, so the empty state always
/// renders something sensible.
struct ContentUnavailableCompat: View {
    let title: String
    let systemImage: String
    let message: String
    var illustration: KleothAssets.Illustration?

    var body: some View {
        VStack(spacing: KleothMetrics.spacingM) {
            if let illustration, let image = KleothAssets.illustration(illustration) {
                KleothIllustration(image: image, size: 132)
            } else {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320)
        }
        // A height of its own: SwiftUI measures the text at zero width, one word
        // or letter a line, and would ask for a window about 1,000 pt tall.
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .padding()
    }
}
