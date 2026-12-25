import Foundation

/// Where a query's words are in a text of the page: in any form, as the index finds them, or beginning with what was typed. One rule
/// for every text, so what is marked never changes when more of the page is there.
///
/// Not thread-safe (`Lemmatizer`).
public final class SearchMarks {
    private let lemmatizer = Lemmatizer()
    private let plans: [TermPlan]
    /// Of each term the words as typed, folded: the last one is a beginning.
    private let typed: [[String]]

    public init(_ query: String) {
        let terms = SearchQuery.parse(query, lemmatizer: lemmatizer).terms
        plans = terms.map(TermPlan.init)
        typed = terms.map { SearchText.tokens($0.display).map(SearchText.fold) }
    }

    /// Nothing to look for: no letter or digit was typed.
    public var isEmpty: Bool { plans.isEmpty }

    /// In order, as UTF-16 offsets; they don't touch each other.
    public func ranges(in text: String) -> [Range<Int>] {
        guard !isEmpty else { return [] }
        let tokens = SearchText.tokenRanges(text)
        let forms = tokens.map { token in lemmatizer.indexForms(text[token]).map { Substring($0) } }
        let folded = tokens.map { SearchText.fold(text[$0]) }
        var found: [Range<Int>] = []
        for (plan, typed) in zip(plans, typed) {
            var position = 0
            while position < tokens.count {
                if let length = plan.match(forms, at: position) ?? begins(typed, forms, folded, at: position) {
                    found.append(position..<(position + length))
                    position += length
                } else {
                    position += 1
                }
            }
        }
        var merged: [Range<Int>] = []
        for range in found.sorted(by: { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }) {
            if let last = merged.last, range.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged.map { tokensRange in
            NSRange(tokens[tokensRange.lowerBound].lowerBound..<tokens[tokensRange.upperBound - 1].upperBound, in: text)
        }.compactMap(Range.init)
    }

    /// The last typed word is a beginning, those before it are whole.
    private func begins(_ typed: [String], _ forms: [[Substring]], _ folded: [String], at position: Int) -> Int? {
        guard let last = typed.last, last.count >= SearchQuery.minPrefixLength, position + typed.count <= folded.count,
              folded[position + typed.count - 1].hasPrefix(last) else { return nil }
        for (offset, word) in typed.dropLast().enumerated() {
            let whole = SearchQuery.forms(Substring(word), lemmatizer)
            guard forms[position + offset].contains(where: { whole.contains(String($0)) }) else { return nil }
        }
        return typed.count
    }
}
