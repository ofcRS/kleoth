import Foundation

/// The list of screen recordings without a view.
public enum ScreenRecordingListing {
    /// In the title and in the transcript.
    public static func matching(_ items: [ScreenRecordingItem], _ text: String) -> [ScreenRecordingItem] {
        guard text.contains(where: { !$0.isWhitespace }) else { return items }
        let text = text.lowercased()
        return items.filter { $0.displayTitle.lowercased().contains(text) || ($0.record?.text.lowercased().contains(text) ?? false) }
    }
}
