import KleothCore
import SwiftUI

extension FoundText {
    /// With the found words marked.
    var marked: AttributedString { .marked(text, marks.map { PageFind.Mark(range: $0, isCurrent: false) }) }
}

extension AttributedString {
    /// The colour behind the words changes no height and no line's end. The current mark isn't told apart by its colour alone.
    static func marked(_ text: String, _ marks: [PageFind.Mark]) -> AttributedString {
        var marked = AttributedString(text)
        for mark in marks {
            guard let words = Range(NSRange(mark.range), in: marked) else { continue }
            marked[words].backgroundColor = mark.isCurrent ? KleothPalette.currentMark : KleothPalette.mark
            marked[words].foregroundColor = .black
            if mark.isCurrent { marked[words].underlineStyle = .single }
        }
        return marked
    }
}
