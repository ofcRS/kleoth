import Foundation

/// The list of screen recordings without a view.
public enum ScreenRecordingListing {
    /// In the title and in the transcript.
    public static func matching(_ items: [ScreenRecordingItem], _ text: String) -> [ScreenRecordingItem] {
        guard text.contains(where: { !$0.isWhitespace }) else { return items }
        let text = text.lowercased()
        return items.filter { searched($0).contains { $0.contains(text) } }
    }

    static func searched(_ item: ScreenRecordingItem) -> [String] { [item.displayTitle.lowercased(), item.record?.text.lowercased() ?? ""] }
}
