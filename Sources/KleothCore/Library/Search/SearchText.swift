import Foundation
import NaturalLanguage

/// Words and their base forms for meeting search (meetings-MCP design §4).
///
/// A token is a run of letters, digits and combining marks; anything else
/// separates tokens (so `e-mail` is `e` + `mail`). Folding = lower case, `ё`
/// read as `е`, accents dropped from Latin letters (`café` = `cafe`); `й` stays.
public enum SearchText {
    /// Tokens longer than this (hashes, URLs glued together) are not words.
    static let maxTokenScalars = 48

    private static let wordScalars = CharacterSet.alphanumerics

    /// The ranges of `text`'s tokens, in order.
    public static func tokenRanges(_ text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        let scalars = text.unicodeScalars
        var start: String.Index?
        var length = 0
        var index = scalars.startIndex
        while index < scalars.endIndex {
            if wordScalars.contains(scalars[index]) {
                if start == nil { start = index; length = 0 }
                length += 1
            } else if let tokenStart = start {
                if length <= maxTokenScalars { result.append(tokenStart..<index) }
                start = nil
            }
            index = scalars.index(after: index)
        }
        if let tokenStart = start, length <= maxTokenScalars { result.append(tokenStart..<scalars.endIndex) }
        return result
    }

    public static func tokens(_ text: String) -> [Substring] {
        tokenRanges(text).map { text[$0] }
    }

    /// Lower case, `ё` → `е`, Latin accents dropped.
    public static func fold<S: StringProtocol>(_ text: S) -> String {
        let lowered = text.lowercased()
        var needsWork = false
        for scalar in lowered.unicodeScalars where scalar.value >= 0x00C0 {
            if scalar == "ё" || scalar.value <= 0x024F || (0x0300...0x036F).contains(scalar.value) {
                needsWork = true
                break
            }
        }
        guard needsWork else { return lowered }
        var out = String.UnicodeScalarView()
        // Composed first, so a decomposed `й` (и + breve) keeps its breve.
        for scalar in lowered.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar == "ё" {
                out.append("е")
            } else if (0x00C0...0x024F).contains(scalar.value) {
                let stripped = String(scalar).folding(options: .diacriticInsensitive, locale: nil)
                out.append(contentsOf: stripped.unicodeScalars)
            } else if (0x0300...0x036F).contains(scalar.value) {
                // A combining accent after a Latin letter; `й`'s breve is precomposed, untouched.
                continue
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    static func hasCyrillic<S: StringProtocol>(_ text: S) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    static func hasLatinLetter<S: StringProtocol>(_ text: S) -> Bool {
        text.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || (0x00C0...0x024F).contains($0.value) }
    }

    /// Whether this Mac's NaturalLanguage has base forms for `language`.
    public static func hasLemmas(for language: NLLanguage) -> Bool {
        NLTagger.availableTagSchemes(for: .word, language: language).contains(.lemma)
    }
}

/// A word's folded base form, one word at a time and remembered: the same
/// spelling always gets the same base form, in a meeting and in a query, so
/// `встречи` and `встречу` both find `встреча` and `meetings` finds `meeting`.
/// Words in Cyrillic are read as Russian, words in Latin letters as English;
/// a word NaturalLanguage does not know keeps its folded spelling.
///
/// One instance per thread (`NLTagger` is not thread-safe). A Mac without
/// base forms for a language gets no tag back and keeps spellings; asking
/// `availableTagSchemes` first would cost ~90 ms per language per process.
///
/// Russian written without ё (`елки`, `легкий`, `шел`) is unknown to
/// NaturalLanguage: when a Russian word gets no base form, each `е` in turn is
/// tried as `ё` and the first spelling that has one is used, so `елки`,
/// `ёлки` and `ёлка` all read as `елка` (design §10).
public final class Lemmatizer {
    private let tagger = NLTagger(tagSchemes: [.lemma])
    private var memo: [Substring: String] = [:]

    /// At most this many `е` are tried as `ё` in one word.
    static let maxYoTries = 4

    public init() {}

    /// The folded base form of one token, as written.
    public func lemma(_ token: Substring) -> String {
        if let known = memo[token] { return known }
        let result = SearchText.fold(baseForm(token) ?? String(token))
            .replacingOccurrences(of: " ", with: "_")
        memo[token] = result
        return result
    }

    public func lemma(_ token: String) -> String { lemma(Substring(token)) }

    /// The base forms a token in a meeting is indexed under: its own, and for
    /// a word with a capital (the start of a sentence), the lower-case word's
    /// when that differs (`Стали` alone is сталь, steel; `стали` is стать).
    func indexForms(_ token: Substring) -> [String] {
        let primary = lemma(token)
        guard token.contains(where: \.isUppercase) else { return [primary] }
        let lowered = lemma(Substring(token.lowercased()))
        return lowered == primary ? [primary] : [primary, lowered]
    }

    private func baseForm(_ token: Substring) -> String? {
        let language: NLLanguage
        if SearchText.hasCyrillic(token) {
            language = .russian
        } else if SearchText.hasLatinLetter(token) {
            language = .english
        } else {
            return nil
        }
        let word = String(token)
        if let value = tag(word, language) { return value }
        guard language == .russian else { return nil }
        // Written without ё? Try each е as ё.
        let scalars = Array(word.unicodeScalars)
        var tries = 0
        for (index, scalar) in scalars.enumerated() where scalar == "е" || scalar == "Е" {
            guard tries < Self.maxYoTries else { break }
            tries += 1
            var variant = scalars
            variant[index] = scalar == "е" ? "ё" : "Ё"
            var view = String.UnicodeScalarView()
            view.append(contentsOf: variant)
            if let value = tag(String(view), language) { return value }
        }
        return nil
    }

    private func tag(_ word: String, _ language: NLLanguage) -> String? {
        tagger.string = word
        tagger.setLanguage(language, range: word.startIndex..<word.endIndex)
        let (tag, _) = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma)
        guard let value = tag?.rawValue, !value.isEmpty else { return nil }
        return value
    }
}
