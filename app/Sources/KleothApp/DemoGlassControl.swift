import AppKit
import SwiftUI

/// A window with nothing of ours in it but a colour and two toolbar menus. macOS sometimes leaves the glass of a window that nobody sees as it
/// is; when it does that here too, the `page` script can't blame our page.
@MainActor final class DemoGlassControl {
    enum Verdict { case follows, fails, notChecked }

    private let page: DemoPage

    init(_ cover: Color, size: CGSize, appearance: NSAppearance.Name) {
        page = DemoPage(Bare(cover: cover), size: size, appearance: appearance)
        page.window.titlebarAppearsTransparent = true
        page.window.titlebarSeparatorStyle = .none
        page.window.titleVisibility = .hidden
    }

    /// Over the colour or over the plain background, as ours.
    func scroll(onCover isOnCover: Bool) {
        func find(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView).flatMap { ($0.documentView?.frame.height ?? 0) > 3_000 ? $0 : nil } ?? view.subviews.lazy.compactMap(find).first
        }
        guard let scroll = page.window.contentView.flatMap(find) else { return }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: isOnCover ? 0 : 2_000))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var isDark: Bool? { Self.isDark(page) }
    func close() { page.close() }

    /// Of the last two buttons; nil when they don't agree or can't be read.
    static func isDark(_ page: DemoPage) -> Bool? {
        let glass = page.buttons(2).map { $0.glass < 0.3 }
        return glass.count == 2 && glass[0] == glass[1] ? glass[0] : nil
    }

    static func verdict(ours: Bool, control: Bool) -> Verdict { ours ? .follows : control ? .fails : .notChecked }

    private struct Bare: View {
        let cover: Color

        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    cover.frame(height: 700)
                    Color(nsColor: .windowBackgroundColor).frame(height: 3_000)
                }
            }
            .ignoresSafeArea()
            .toolbar {
                ToolbarItem { Spacer() }
                ToolbarItem { Menu { Button("One") {} } label: { Label("Copy", systemImage: "doc.on.doc").labelStyle(.titleAndIcon) } }
                ToolbarItem { Menu { Button("Two") {} } label: { Label("More", systemImage: "ellipsis.circle") } }
            }
        }
    }
}
