import AppKit
import Combine
import KleothCore
import SwiftUI

/// The picture in the menu bar. That something records comes straight from the controllers, as an argument: nothing stands between a hot
/// microphone and its sign.
struct MenuBarIconView: View {
    let isRecording: Bool
    @ObservedObject private var work = MenuBarWork.shared

    var body: some View {
        let icon = MenuBarIcon(isRecording: isRecording, isWorking: work.isWorking, hasFailed: work.hasFailed)
        Image(nsImage: MenuBarPicture.image(icon))
            .accessibilityLabel(MenuText.icon(icon))
    }
}

/// Whether Kleoth works on something and whether something failed. Of its own, so the label is not drawn again with every change of the
/// controllers, and hundreds of meetings are not looked through each time.
@MainActor final class MenuBarWork: ObservableObject {
    static let shared = MenuBarWork()

    @Published private(set) var isWorking = false
    @Published private(set) var hasFailed = false
    private var changes: AnyCancellable?

    private init() {}

    func follow(_ recording: RecordingController, _ screen: ScreenRecordingController) {
        guard changes == nil else { return }
        changes = recording.objectWillChange.merge(with: screen.objectWillChange)
            .throttle(for: .seconds(0.25), scheduler: DispatchQueue.main, latest: true)
            // It tells before the new value is there.
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak recording, weak screen] _ in
                MainActor.assumeIsolated {
                    guard let self, let recording, let screen else { return }
                    self.look(recording, screen)
                }
            }
        look(recording, screen)
    }

    private func look(_ recording: RecordingController, _ screen: ScreenRecordingController) {
        let works = recording.isProcessing || recording.isSavingMeeting || !screen.transcribingPaths.isEmpty
        let failed = recording.recentMeetings.contains { MenuBarIcon.counts(recording.condition(of: $0)) }
        if isWorking != works { isWorking = works }
        if hasFailed != failed { hasFailed = failed }
    }
}

/// The lyre, with three dots at its foot, a dot at the top right, or both; while something records, the system's sign. One size for all, so
/// the neighbours in the bar stay where they are. Templates: the bar gives them their colour.
@MainActor enum MenuBarPicture {
    private static var made: [MenuBarIcon: NSImage] = [:]

    static func image(_ icon: MenuBarIcon) -> NSImage {
        if let image = made[icon] { return image }
        let lyre = KleothAssets.menuBarGlyph()
        let sign = icon.isRecording ? "record.circle" : lyre == nil ? "waveform" : nil
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { box in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            if let symbol = sign.flatMap({ NSImage(systemSymbolName: $0, accessibilityDescription: nil) })?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) {
                symbol.draw(in: NSRect(x: (box.width - symbol.size.width) / 2, y: (box.height - symbol.size.height) / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            } else if let lyre {
                lyre.draw(in: NSRect(x: 3, y: 0, width: lyre.size.width, height: lyre.size.height))
            }
            func cut(_ body: () -> Void) {
                context.setBlendMode(.clear)
                body()
                context.setBlendMode(.normal)
            }
            context.setFillColor(.black)
            if icon.isWorking {
                cut { context.fill(CGRect(x: 2, y: 0, width: 16, height: 5)) }
                for dot in 0..<3 { context.fillEllipse(in: CGRect(x: 4 + CGFloat(dot) * 4.75, y: 0.5, width: 3, height: 3)) }
            }
            if icon.hasFailed {
                let dot = CGRect(x: 14, y: 12, width: 6, height: 6)
                cut { context.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5)) }
                context.fillEllipse(in: dot)
            }
            return true
        }
        image.isTemplate = true
        // The bar's button reads this and not the view's label.
        image.accessibilityDescription = MenuText.icon(icon)
        made[icon] = image
        return image
    }
}
