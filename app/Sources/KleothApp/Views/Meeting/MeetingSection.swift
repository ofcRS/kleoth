import AppKit
import SwiftUI

/// What the meeting page is built from (design `docs/plans/2026-12-23-redesign.md`).
enum MeetingPageMetrics {
    /// The page's text column, at most. By `.frame(maxWidth:)`: `.frame(width:)` with a `GeometryReader`'s
    /// width doubles the time of a resize.
    static let column: CGFloat = 680
    static let sidePadding: CGFloat = 32
    static let narrowSidePadding: CGFloat = 20
    /// Under this width owner, due and names go under each other.
    static let narrow: CGFloat = 520
    static let playerHeight: CGFloat = 48
    /// Room for the player, which lies over the page.
    static let bottomPadding: CGFloat = 78
}

/// Title, small text beside it, links on the right, a line above.
struct MeetingSection<Trailing: View, Content: View>: View {
    private let title: String
    private let detail: String?
    private let trailing: Trailing
    private let content: Content

    init(_ title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KleothMetrics.spacingM) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingS) {
                Text(title)
                    .font(KleothFont.section)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail)
                        .font(KleothFont.small)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: KleothMetrics.spacingS)
                HStack(alignment: .firstTextBaseline, spacing: KleothMetrics.spacingL) { trailing }
            }
            content
        }
    }
}

extension MeetingSection where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, detail: detail, trailing: { EmptyView() }, content: content)
    }
}

/// "Copy Tasks", and "Copied" for 1.5 s after a click, which VoiceOver says.
/// `text` nil: nothing is copied, and what is on the clipboard stays.
struct CopyLink: View {
    private let title: String
    private let text: () -> String?
    /// The click shown as "Copied"; a new one starts the time again.
    @State private var copied: UUID?

    init(_ title: String, text: @escaping () -> String?) {
        self.title = title
        self.text = text
    }

    var body: some View {
        Button(copied == nil ? title : "Copied") {
            guard let text = text() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = UUID()
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [.announcement: "Copied", .priority: NSAccessibilityPriorityLevel.medium.rawValue]
            )
        }
        .buttonStyle(.link)
        .font(KleothFont.small)
        .accessibilityLabel(title)
        .task(id: copied) {
            guard copied != nil, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            copied = nil
        }
    }
}
