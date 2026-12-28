import AppKit
import KleothCore
import SwiftUI

/// Every row of the list of meetings is as high as what it shows. A lower one loses its last line.
@MainActor enum DemoRows {
    /// Between a row's edges and its content, both sides together.
    private static let insets = CGSize(width: 32, height: 8)

    /// The rows that are drawn and not as high as their content is at the width they have, and how many were looked at.
    static func wrong(_ table: NSTableView?, _ covers: CoverController) -> (wrong: [String], count: Int) {
        guard let table else { return (["no list"], 0) }
        let rows = MeetingsList.shownInDemo.flatMap { [nil] + $0.rows.map(Optional.some) }
        guard table.numberOfRows == rows.count else { return (["\(table.numberOfRows) rows, not \(rows.count)"], 0) }
        var wrong: [String] = [], count = 0
        for (row, content) in rows.enumerated() {
            guard let content, let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
            let alone = MeetingRow(content: content, isRenaming: false).environmentObject(covers).frame(width: table.bounds.width - insets.width)
            let needed = NSHostingView(rootView: alone).fittingSize.height + insets.height
            let height = min(table.rect(ofRow: row).height, cell.frame.height)
            count += 1
            if abs(height - needed) > 0.5 { wrong.append("\(content.title.prefix(24)): \(height) of \(needed)") }
        }
        return (wrong, count)
    }
}
