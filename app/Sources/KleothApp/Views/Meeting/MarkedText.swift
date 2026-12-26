import AppKit
import KleothCore
import SwiftUI

/// A text of the page with the found words marked. The page can go to it.
struct MarkedText: View {
    let text: String
    let place: PageFind.Place
    @ObservedObject var marks: PageMarks

    init(_ text: String, _ place: PageFind.Place, _ marks: PageMarks) {
        self.text = text
        self.place = place
        self.marks = marks
    }

    var body: some View { Text(marks.text(text, at: place)).background { marks.marker(at: place) } }
}

extension FoundText {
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

/// How high SwiftUI will draw a text. Also off the main thread.
enum TextHeight {
    static func of(_ text: String, font: NSFont = body, lineSpacing: CGFloat = 0, width: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        return (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]).height
    }

    /// Down to the top of the line that `offset` is in.
    static func above(_ offset: Int, in text: String, font: NSFont = body, lineSpacing: CGFloat = 0, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let words = (text as NSString).substring(to: min(offset, text.utf16.count))
        return max(0, of(words, font: font, lineSpacing: lineSpacing, width: width) - of("x", font: font, lineSpacing: lineSpacing, width: width))
    }

    static var body: NSFont { .preferredFont(forTextStyle: .body) }
}
