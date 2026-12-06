import Foundation

/// A search as typed: words, `"phrases in quotes"` and `prefix*` words
/// (meetings-MCP design §4.2). Each word is matched by its base form, so any
/// inflection of it matches any other.
public struct SearchQuery: Sendable, Equatable {
    public enum Term: Sendable, Equatable {
        /// Matches a token whose base form is one of `forms`.
        case word(display: String, forms: Set<String>)
        /// Matches a token whose base form starts with `folded`.
        case prefix(display: String, folded: String)
        /// Consecutive tokens matching each word in turn.
        case phrase(display: String, words: [Set<String>])

        public var display: String {
            switch self {
            case .word(let display, _), .prefix(let display, _), .phrase(let display, _): return display
            }
        }
    }

    public var terms: [Term]

    /// At most this many terms are read from a query.
    public static let maxTerms = 12
    /// A prefix shorter than this matches too much to be useful.
    public static let minPrefixLength = 2

    public var isEmpty: Bool { terms.isEmpty }

    public init(terms: [Term]) {
        self.terms = terms
    }

    public static func parse(_ text: String, lemmatizer: Lemmatizer) -> SearchQuery {
        var terms: [Term] = []
        var seen = Set<String>()
        func add(_ term: Term) {
            guard terms.count < maxTerms, seen.insert(SearchText.fold(term.display)).inserted else { return }
            terms.append(term)
        }
        for chunk in chunks(text) {
            if chunk.quoted {
                let words = SearchText.tokens(chunk.text)
                if words.count == 1 {
                    add(.word(display: String(words[0]), forms: forms(words[0], lemmatizer)))
                } else if words.count > 1 {
                    add(.phrase(display: words.joined(separator: " "), words: words.map { forms($0, lemmatizer) }))
                }
                continue
            }
            let words = SearchText.tokens(chunk.text)
            // A chunk with no space in it that is several tokens (e-mail, CI/CD, из-за, 5.14) is one
            // phrase: its parts must stand together.
            if words.count > 1 {
                let display = chunk.text.hasSuffix("*") ? String(chunk.text.dropLast()) : chunk.text
                add(.phrase(display: display.trimmingCharacters(in: .punctuationCharacters), words: words.map { forms($0, lemmatizer) }))
                continue
            }
            guard let word = words.first else { continue }
            if chunk.text.hasSuffix("*") {
                let folded = SearchText.fold(word)
                if folded.count >= minPrefixLength {
                    add(.prefix(display: "\(word)*", folded: folded))
                    continue
                }
            }
            add(.word(display: String(word), forms: forms(word, lemmatizer)))
        }
        return SearchQuery(terms: terms)
    }

    /// Every base form a typed word can stand for: as typed, capitalized
    /// (names), lower case, its own folded spelling, and the base form of its
    /// base form (NaturalLanguage reads `meetings` as the noun `meeting` but
    /// `meeting` alone as the verb `meet`, which is how a meeting's own
    /// "meeting" is indexed). A form is one token.
    static func forms(_ word: Substring, _ lemmatizer: Lemmatizer) -> Set<String> {
        let lower = word.lowercased()
        let capitalized = lower.prefix(1).uppercased() + lower.dropFirst()
        let lowerLemma = lemmatizer.lemma(Substring(lower))
        return [
            SearchText.fold(word),
            lemmatizer.lemma(word),
            lowerLemma,
            lemmatizer.lemma(Substring(capitalized)),
            lemmatizer.lemma(Substring(lowerLemma)),
        ]
    }

    /// Whitespace-separated chunks, a quoted run (`"…"`, `“…”`, `«…»`) as one.
    static func chunks(_ text: String) -> [(text: String, quoted: Bool)] {
        let openers: [Character: Character] = ["\"": "\"", "“": "”", "«": "»", "„": "“"]
        var result: [(String, Bool)] = []
        var current = ""
        var closer: Character?
        func flush(quoted: Bool) {
            if !current.trimmingCharacters(in: .whitespaces).isEmpty { result.append((current, quoted)) }
            current = ""
        }
        for character in text {
            if let close = closer {
                if character == close || (close == "\"" && character == "”") {
                    flush(quoted: true)
                    closer = nil
                } else {
                    current.append(character)
                }
            } else if let close = openers[character] {
                flush(quoted: false)
                closer = close
            } else if character.isWhitespace {
                flush(quoted: false)
            } else {
                current.append(character)
            }
        }
        flush(quoted: closer != nil)
        return result
    }
}
