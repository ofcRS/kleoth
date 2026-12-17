import Foundation

/// Keeps the meeting's people out of a cover (covers looks and rating design
/// §3.4). The scene step is told never to name a participant; this checks it,
/// without asking a model, before anything reaches the image engine.
///
/// Whole words, whatever the accents or possessive: "Annapurna" is not Anna,
/// but the Anna of "AnnaBot" is. A Cyrillic name is compared with its usual
/// Latin spellings, and a Latin one with a Cyrillic word, through one
/// canonical spelling (`canonical(_:)`); within Latin, spellings of one name
/// (Yulia, Julia) are matched from four letters, so Ian is never Jan.
///
/// A false hit costs one more scene call and, if it stays, a word taken out of
/// the picture, never the cover (design §11); a miss puts a participant's name
/// in front of the image engine. So the checker leans towards names, and lets
/// a word through only where it plainly reads as a word:
/// - in lower case, a word that is also an English or Russian word ("roman
///   numerals", "aloe vera"); any other lower-case name counts;
/// - a surname that is also a word, where a sentence opens ("Stone steps");
///   a first name counts there too ("Max holds…");
/// - a given name that is also a place or an adjective where it reads as one:
///   after "a"/"the" before a noun ("a Roman mosaic"), or for a place after
///   "of"/"in"/"over" ("a map of Asia");
/// - two letters in capitals in a sentence (AI, LI); lettered, they count.
public struct CoverNameGuard: Sendable, Equatable {
    /// What a name is replaced with in text that is kept but never drawn.
    public static let stand = "someone"

    private struct Name: Sendable, Hashable {
        /// Lower case, no accents, letters only.
        var folded: String
        var canonical: Set<String>
        var isCyrillic: Bool
        /// The first word of a person's name: where a sentence opens it is
        /// still the name ("Max holds…"), unlike a surname that is a word.
        var isFirst: Bool
    }

    private let names: Set<Name>

    public init(names: [String]) {
        self.names = Set(names.flatMap(Self.nameParts).map { part in
            let folded = Self.folded(part.word)
            return Name(folded: folded, canonical: Self.canonical(folded), isCyrillic: Self.isCyrillic(folded),
                        isFirst: part.isFirst)
        })
    }

    /// Everyone the meeting's own files name: participants, the calendar's
    /// attendees and organizer, renamed speakers, owners and highlights.
    public init(meetingDir: URL) {
        self.init(names: Self.names(in: meetingDir))
    }

    public var isEmpty: Bool { names.isEmpty }

    // MARK: - Checking

    /// The names found in a piece of prose, as written there, each once.
    public func hits(in text: String) -> [String] {
        var seen = Set<String>()
        return ranges(in: text).map { String(text[$0]) }.filter { seen.insert($0).inserted }
    }

    /// Whether a word to be lettered into the picture is somebody's name. It
    /// has no sentence around it to tell a word from a name by, so here every
    /// spelling of a name counts, an ordinary word or a place included.
    public func isHit(word: String) -> Bool {
        let folded = Self.folded(word)
        guard folded.count > 1 else { return false }
        let variants = !Self.neverNames.contains(folded)
        return names.contains { $0.folded == folded || (variants && Self.isVariant(of: $0, folded)) }
    }

    /// `text` with every name replaced by "someone".
    public func redacted(_ text: String) -> String {
        var out = text
        for range in ranges(in: text).reversed() { out.replaceSubrange(range, with: Self.stand) }
        return out
    }

    private func ranges(in text: String) -> [Range<String.Index>] {
        guard !names.isEmpty else { return [] }
        return Self.words(in: text).flatMap { range -> [Range<String.Index>] in
            if isHit(range, in: text) { return [range] }
            return Self.compoundParts(of: range, in: text).filter { isSpelledHit(Self.folded(String(text[$0]))) }
        }
    }

    private func isHit(_ range: Range<String.Index>, in text: String) -> Bool {
        let word = text[range]
        let folded = Self.folded(String(word))
        guard folded.count > 1, let initial = word.first else { return false }
        // "a jar labelled petrova" is a name; "roman numerals" and "aloe vera" are words.
        if !initial.isUppercase {
            return folded.count >= 6 && !Self.isWord(folded) && isSpelledHit(folded)
        }
        // Li, Bo: as written; AI and LI in capitals are initialisms.
        if folded.count == 2 {
            guard word.dropFirst().allSatisfy({ !$0.isLetter || $0.isLowercase }) else { return false }
            return isSpelledHit(folded)
        }
        let variants = !Self.neverNames.contains(folded)
        let matches = names.filter { $0.folded == folded || (variants && Self.isVariant(of: $0, folded)) }
        guard !matches.isEmpty else { return false }
        if Self.readsAsPlace(folded, range, in: text) { return false }
        // "Stone steps lead up": a surname that is a word, where a sentence opens.
        if Self.ordinaryWords.contains(folded), Self.opensSentence(range.lowerBound, in: text),
           !matches.contains(where: \.isFirst) { return false }
        return true
    }

    /// A name spelled exactly so, or in the other script: never a variant
    /// within one script, which a word in lower case or part of a compound
    /// would match too easily.
    private func isSpelledHit(_ folded: String) -> Bool {
        let cyrillic = Self.isCyrillic(folded)
        return names.contains { name in
            name.folded == folded
                || (name.isCyrillic != cyrillic && min(name.folded.count, folded.count) >= 2
                    && !name.canonical.isDisjoint(with: Self.canonical(folded)))
        }
    }

    /// Another spelling of the same name: across the scripts from two letters
    /// (Ян, Yan; Макс, Max), within one from four (Julia for Yulia, never Jan
    /// for Ian or Cat for Kat).
    private static func isVariant(of name: Name, _ folded: String) -> Bool {
        let shortest = min(name.folded.count, folded.count)
        guard shortest >= (name.isCyrillic != isCyrillic(folded) ? 2 : 4) else { return false }
        return !name.canonical.isDisjoint(with: canonical(folded))
    }

    /// A given name that is also a place or an adjective, where it reads as
    /// one: after "a" or "the" ("a Roman mosaic", "the Roman Empire", "the
    /// Milan skyline"), before a noun it so often goes with ("Roman numerals",
    /// "Victoria Station"), or for a place after "of", "in", "over" ("a map
    /// of Asia"). "By Roman", "Roman holds…" and "for Victoria" are names.
    private static func readsAsPlace(_ folded: String, _ range: Range<String.Index>, in text: String) -> Bool {
        let place = placeWords.contains(folded)
        guard place || adjectiveWords.contains(folded) else { return false }
        let before = neighbour(before: range.lowerBound, in: text)?.lowercased()
        if let before, determiners.contains(before) { return true }
        if let after = neighbour(after: range.upperBound, in: text)?.lowercased(), placeNouns.contains(after) { return true }
        return place && before.map(placePrepositions.contains) == true
    }

    /// The word right before or after, with nothing but spaces between.
    private static func neighbour(before index: String.Index, in text: String) -> String? {
        let head = text[..<index]
        guard let last = head.last, last.isWhitespace else { return nil }
        let trimmed = head.reversed().drop(while: \.isWhitespace)
        let word = String(trimmed.prefix(while: \.isLetter).reversed())
        return word.isEmpty ? nil : word
    }

    private static func neighbour(after index: String.Index, in text: String) -> String? {
        let tail = text[index...]
        guard let first = tail.first, first.isWhitespace else { return nil }
        let word = String(tail.drop(while: \.isWhitespace).prefix(while: \.isLetter))
        return word.isEmpty ? nil : word
    }

    /// "AnnaBot", "McDonald": the parts of a word with a capital inside, of
    /// three letters or more, each starting with its capital.
    private static func compoundParts(of range: Range<String.Index>, in text: String) -> [Range<String.Index>] {
        let word = text[range]
        guard word.contains(where: \.isLowercase), word.dropFirst().contains(where: \.isUppercase) else { return [] }
        var parts: [Range<String.Index>] = []
        var start = range.lowerBound
        var index = text.index(after: range.lowerBound)
        while index < range.upperBound {
            if text[index].isUppercase, text[text.index(before: index)].isLowercase {
                parts.append(start..<index)
                start = index
            }
            index = text.index(after: index)
        }
        parts.append(start..<range.upperBound)
        return parts.filter { text[$0].first?.isUppercase == true && folded(String(text[$0])).count >= 3 }
    }

    private static func isWord(_ folded: String) -> Bool {
        ordinaryWords.contains(folded) || placeWords.contains(folded) || adjectiveWords.contains(folded)
            || neverNames.contains(folded) || lowerCaseWords.contains(folded)
    }

    // MARK: - Words

    /// Runs of letters, inner apostrophes included ("O’Brien"), without a
    /// possessive ending.
    static func words(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        func close(_ end: String.Index) {
            guard let from = start else { return }
            start = nil
            var upper = end
            for ending in ["'s", "’s"] where text[from..<end].lowercased().hasSuffix(ending) {
                upper = text.index(end, offsetBy: -2)
            }
            if from < upper { ranges.append(from..<upper) }
        }
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            if character.isLetter {
                if start == nil { start = index }
            } else if !(start != nil && "'’".contains(character) && next < text.endIndex && text[next].isLetter) {
                close(index)
            }
            index = next
        }
        close(text.endIndex)
        return ranges
    }

    private static func opensSentence(_ index: String.Index, in text: String) -> Bool {
        let before = text[..<index].last { !$0.isWhitespace && !"\"“”«»(‘".contains($0) }
        guard let before else { return true }
        return ".!?:…".contains(before)
    }

    // MARK: - Spelling

    static func folded(_ word: String) -> String {
        String(word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                            locale: Locale(identifier: "en_US_POSIX")).filter(\.isLetter))
    }

    private static func isCyrillic(_ folded: String) -> Bool {
        folded.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    /// One spelling for the many a name has: Юлия, Yulia, Yuliya, Iuliia and
    /// Julia all become `iulia`; Александр and Alexander, `aleksander`. More
    /// than one for a Cyrillic word with е: it may be a ё, written without its
    /// dots or folded away, and that is spelled both ways (Petr, Pyotr).
    static func canonical(_ folded: String) -> Set<String> {
        guard isCyrillic(folded) else { return [canonicalLatin(folded)] }
        var spellings = [""]
        for letter in folded {
            let plain = cyrillic[letter] ?? String(letter)
            spellings = letter == "е" && spellings.count < 8
                ? spellings.flatMap { [$0 + plain, $0 + "io"] } : spellings.map { $0 + plain }
        }
        return Set(spellings.map(canonicalLatin))
    }

    private static func canonicalLatin(_ word: String) -> String {
        var text = word
        for (from, to) in [
            ("shch", "sh"), ("sch", "sh"), ("tch", "ch"), ("kh", "h"), ("ph", "f"), ("ck", "k"), ("tz", "ts"),
            ("x", "ks"), ("w", "v"),
        ] { text = text.replacingOccurrences(of: from, with: to) }
        // Sacha, Micha: the French and German spelling of Sasha, Misha.
        text = text.replacingOccurrences(of: "(?<=[aeiouy])ch(?=[aeiouy])", with: "sh", options: .regularExpression)
        var out = ""
        let letters = Array(text)
        for (index, letter) in letters.enumerated() {
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            var mapped = letter
            switch letter {
            // Marc, Nicolai, Cyril; never the "cs" of Macs.
            case "c" where next != "h" && next != "s": mapped = next.map { "eiy".contains($0) } == true ? "s" : "k"
            // "Julia", "Nikolaj"; never "Jira", which is not Ira.
            case "j" where next != "i" && next != "y": mapped = "i"
            case "y": mapped = "i"
            default: break
            }
            if out.last != mapped { out.append(mapped) }
        }
        out = out.replacingOccurrences(of: "ie", with: "e")
        // Aleksandr, Petr → Aleksander, Peter.
        if out.count > 3, out.hasSuffix("r"), let before = out.dropLast().last, !"aeiou".contains(before) {
            out = out.dropLast() + "er"
        }
        return out
    }

    private static let cyrillic: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "ґ": "g", "д": "d", "е": "e", "ё": "e", "є": "e", "ж": "zh", "з": "z",
        "и": "i", "й": "i", "і": "i", "ї": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r",
        "с": "s", "т": "t", "у": "u", "ў": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sh", "ъ": "",
        "ы": "i", "ь": "", "э": "e", "ю": "iu", "я": "ia",
    ]

    // MARK: - Who is a person

    /// The words of one entry that name a person: a display name without its
    /// company, role or team, and an address's local part when it is a
    /// person's (design §11). An entry is a display name, an address, or both
    /// as `Name <address>` (`names(in:)` writes a calendar attendee so).
    ///
    /// - The parts between commas and semicolons are judged one by one. A part
    ///   that opens with a role or a label ("Product manager", "Докладчик по
    ///   …", "Them") describes someone and names nobody, and so does a later
    ///   part that opens in lower case in an entry that has capitals (", who
    ///   ran the tests").
    /// - The rest splits at "/", "and", "и" and "&"; a piece that holds a
    ///   team, a list, a bot or a plural role is left out ("Anna Petrova, Team
    ///   Lead" is Anna Petrova, "Мила и команда" Мила). A word in capitals in an
    ///   entry that has lower case is an initialism (QA, KPI), not a name.
    /// - A display name with no person in it (iOS Team, Release managers) is
    ///   nobody, and so is its address.
    /// - Beside a display name, the address counts only when one of its parts
    ///   agrees with the name; alone, when it reads like a person's (anna@,
    ///   anna.petrova@). Parts under three letters never count, nor an address
    ///   with a role, a team, a list or a tool in it (ios@, jira@, release@).
    static func nameWords(_ entry: String) -> [String] {
        nameParts(entry).map(\.word)
    }

    /// `nameWords`, each with whether it is the first word of a person's name.
    static func nameParts(_ entry: String) -> [(word: String, isFirst: Bool)] {
        let (display, address) = parts(of: entry)
        let people = personWords(display)
        if people.isEmpty, display.contains(where: \.isLetter) { return [] }
        guard let address else { return people }
        let tokens = addressWords(address).enumerated().map { (word: $0.element, isFirst: $0.offset == 0) }
        if people.isEmpty { return tokens }
        // A name in another script (王伟) can't be compared with the address: both count.
        guard display.unicodeScalars.contains(where: isLatinOrCyrillic) else { return people + tokens }
        let named = people.map { folded($0.word) }
        let agrees = tokens.map { folded($0.word) }.contains { token in
            named.contains { name in
                name == token || (min(name.count, token.count) >= 3 && !canonical(name).isDisjoint(with: canonical(token)))
            }
        }
        return agrees ? people + tokens.filter { !named.contains(folded($0.word)) } : people
    }

    private static func isLatinOrCyrillic(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || (0x00C0...0x024F).contains(scalar.value)
            || (0x0400...0x04FF).contains(scalar.value)
    }

    private static func parts(of entry: String) -> (display: String, address: String?) {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        func isAddress(_ text: String) -> Bool { text.contains("@") && !text.contains(where: \.isWhitespace) }
        if let match = text.range(of: #"<[^<>\s]+@[^<>\s]+>$"#, options: .regularExpression) {
            // A calendar with no display name repeats the address there.
            let display = text[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
            return (isAddress(display) ? "" : display, String(text[match].dropFirst().dropLast()))
        }
        return isAddress(text) ? ("", text) : (text, nil)
    }

    private static func personWords(_ display: String) -> [(word: String, isFirst: Bool)] {
        var text = display.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\s[-–—·•@]\s|\||\s(at|from|из)\s).*$"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        let hasLowerCase = text.contains(where: \.isLowercase)
        let hasUpperCase = text.contains(where: \.isUppercase)
        var people: [(word: String, isFirst: Bool)] = []
        for (index, whole) in text.split(whereSeparator: { ",;".contains($0) }).map(String.init).enumerated() {
            var part = whole
            let ranges = words(in: part)
            guard let opening = ranges.first else { continue }
            let first = part[opening].lowercased()
            if isGroup(first) { continue }
            if index > 0, hasUpperCase, part[opening].first?.isLowercase == true { continue }
            // A role before a name describes the person ("PM Anna", "Тимлид
            // Иван"); with no name after it, or a lower-case word or a
            // preposition, it describes someone unnamed ("Product manager",
            // "Speaker on Harbor", "Модератор созвона").
            if roles.contains(first) {
                guard let next = ranges.first(where: { !roles.contains(part[$0].lowercased()) }) else { continue }
                let word = part[next]
                if word.first?.isLowercase == true || connectors.contains(word.lowercased()) { continue }
                part = String(part[next.lowerBound...])
            }
            let pieces = part.replacingOccurrences(of: #"/|&|\s(and|и)\s"#, with: "\u{1}", options: .regularExpression)
            for piece in pieces.split(separator: "\u{1}").map(String.init) {
                // A short word in capitals beside lower case is an initialism
                // (QA, KPI); a longer one is a surname (Jean DUPONT).
                let words = words(in: piece).map { String(piece[$0]) }
                    .filter { !(hasLowerCase && (2...4).contains($0.count) && $0 == $0.uppercased()) }
                // A team or a service is nobody: "Acme Support", "Lighthouse Engineering"
                // (a service word that is also a given name may open a name: Dev Patel).
                if words.enumerated().contains(where: { index, word in
                    let lower = word.lowercased()
                    return isGroup(lower) || (isService(lower) && !(index == 0 && serviceNames.contains(lower)))
                }) { continue }
                let capitalized = words.filter { $0.first?.isUppercase == true }
                let kept = (capitalized.isEmpty ? words : capitalized).filter { $0.count > 1 && !roles.contains($0.lowercased()) }
                people += kept.enumerated().map { (word: $0.element, isFirst: $0.offset == 0) }
            }
        }
        return people
    }

    /// A team, a list, a bot or a room, or a plural role (engineers).
    private static func isGroup(_ word: String) -> Bool {
        if groups.contains(word) { return true }
        guard !roles.contains(word) else { return false }
        for suffix in ["es", "s"] where word.hasSuffix(suffix) {
            if roles.contains(String(word.dropLast(suffix.count))) { return true }
        }
        return false
    }

    /// An address's local part as words: runs of three letters or more,
    /// without particles (joao.da.silva@) or a person's role (kira.cto@).
    /// A team, a list, a service or a tool anywhere makes the address a list
    /// and nobody (support.team@, no-reply@, ios@, lighthouse-eng@,
    /// acme-support@): a list named after a product never makes the product
    /// a name. Only a service word that is also a given name may open a
    /// person's address (dev.patel@ is Dev Patel; lighthouse-dev@ a list).
    private static func addressWords(_ address: String) -> [String] {
        let local = address.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        let parts = local.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }
        let named = parts.filter { !particles.contains($0) }
        for (index, part) in named.enumerated() where isGroup(part) || replyServices.contains(part) || isService(part) {
            guard index == 0, serviceNames.contains(part), named.count > 1 else { return [] }
        }
        let people = named.enumerated().filter { index, part in
            part.count >= 3 && !(roles.contains(part) && !(index == 0 && serviceNames.contains(part)))
        }
        let original = local.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { !particles.contains($0.lowercased()) }
        return people.map { original[$0.offset] }
    }

    /// A word that names a team, a service or a tool in an address.
    private static func isService(_ part: String) -> Bool {
        notPeople.contains(part) || addressServices.contains(part)
    }

    /// Reads the names out of `meta.json`, `speakers.json` and `summary.json`,
    /// each on its own and tolerantly: an unreadable file costs its own names.
    static func names(in meetingDir: URL) -> [String] {
        func object(_ name: String) -> [String: Any] {
            guard let data = MeetingFiles.read(meetingDir.appendingPathComponent(name), maxBytes: 16 << 20) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        // Name and address as one entry, so the address is judged with its name.
        // A summary or a renamed speaker puts names in brackets after a label
        // ("Them (Kira)"); a calendar or a participant list, a company there.
        func bracketed(_ entry: String) -> String {
            entry.replacingOccurrences(of: "(", with: ", ").replacingOccurrences(of: "[", with: ", ")
                .replacingOccurrences(of: ")", with: "").replacingOccurrences(of: "]", with: "")
        }
        func people(_ value: Any?) -> [String] {
            ((value as? [Any]) ?? [value].compactMap { $0 }).compactMap { $0 as? [String: Any] }.compactMap { person in
                let name = (person["name"] as? String).map(LiveCheckPrompt.singleLine) ?? ""
                let email = (person["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !name.isEmpty, !email.isEmpty, !email.contains(where: \.isWhitespace) { return "\(name) <\(email)>" }
                return name.isEmpty ? (email.isEmpty ? nil : email) : name
            }
        }
        let meta = object("meta.json"), summary = object("summary.json")
        let context = meta["context"] as? [String: Any] ?? [:]
        var names = (meta["participants"] as? [Any] ?? []).compactMap { $0 as? String }
        names += people(context["calendar_attendees"]) + people(context["calendar_organizer"])
        names += (object("speakers.json")["names"] as? [String: Any] ?? [:]).values.compactMap { $0 as? String }.map(bracketed)
        names += (summary["action_items"] as? [[String: Any]] ?? []).compactMap { $0["owner"] as? String }.map(bracketed)
        names += (summary["per_speaker_highlights"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? String }.map(bracketed)
        return names
    }

    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// A part of an entry with one of these is a group, a list, a bot or a
    /// room, not a person.
    private static let groups = set("""
        team teams group groups room rooms everyone everybody all staff department board committee conference meeting crew
        squad guild chapter tribe participants attendees list lists channel alias announcements notifications alerts bot bots
        notetaker recorder noreply claude codex chatgpt copilot gemini otter fireflies fathom granola команда команды группа
        все всем отдел переговорка переговорная комната участники коллеги разработчики менеджеры инженеры дизайнеры аналитики
        тестировщики новички новенькие рассылка бот
        """)

    /// Particles inside a name, in an address too (maria.de.la.cruz@).
    private static let particles = set("von van de der den di da la le el al bin ibn du del della dos das ter")

    /// Roles that are also a team or a service in an address (support@,
    /// design-team@): beside `notPeople`, they make it a list. The other roles
    /// (cto, pm, lead) describe the person and are dropped.
    private static let addressServices = set("""
        support marketing finance legal ops office admin info hello contact mail help calendar booking backend frontend
        mobile web data infra platform docs security analytics content growth devops design product project qa hr sales
        team
        """)

    /// Service words that are also given names: one may open a person's
    /// address (dev.patel@).
    private static let serviceNames = set("dev")

    /// Address parts of a reply or bounce service: never a person.
    private static let replyServices = set("reply noreply donotreply mailer daemon bounce bounces postmaster notification notifications alerts")

    /// Words after a role that make it a description, not a title before a
    /// name ("Speaker on Harbor", "Ответственный за релиз").
    private static let connectors = set("""
        on of for from at by in with about to who which that whose as по за из от с со про для о об в на у при как который
        которая которое которые кто
        """)

    /// Address parts that name a service, a list or a tool, never a person.
    private static let notPeople = set("""
        ios android jira confluence github gitlab bitbucket slack notion figma release releases deploy deploys build builds
        ci cd alert monitoring status billing invoice invoices payment payments payroll accounting accounts orders service
        services care community feedback press media events partners investors recruiting hiring talent careers jobs people
        engineering eng research products ux ui test tests testing dev devs prod staging it pr root postmaster webmaster
        bookings meet meetings zoom notification news newsletter digest updates privacy abuse compliance donotreply noreply
        reply mailer daemon bounce bounces robot system info admin office contact contacts sales marketing finance legal ops
        help helpdesk mail calendar reception general staff all everyone
        """)

    /// Labels, roles and particles that stand in or beside a name.
    private static let roles = set("""
        you me them they speaker unassigned unknown none nobody user host guest participant attendee organizer manager product
        project engineer developer designer design lead head chief officer director founder ceo cto coo cfo cpo cmo vp qa hr pm
        po intern analyst consultant recruiter interviewer interviewee candidate customer client agent assistant bot sales
        support marketing finance legal ops office admin info hello contact mail help noreply reply calendar booking backend
        frontend mobile web data infra platform docs security analytics content growth devops dr mr mrs ms miss prof sir jr sr
        phd the and owner moderator coordinator organiser representative mentor
        expert author reviewer member colleague someone somebody person tester architect stakeholder facilitator presenter
        panelist вы ты он она они я собеседник докладчик спикер ведущий ведущая участник участница менеджер разработчик
        разработчица дизайнер тимлид техлид лид руководитель руководство директор клиент заказчик заказчица кандидат
        интервьюер рекрутер аналитик тестировщик тестировщица инженер архитектор продакт продукт модератор координатор
        организатор ответственный представитель коллега наставник ментор стажёр стажер гость эксперт автор владелец
        неизвестно назначен назначено не
        """)

    /// Words that are never anybody's given name: never matched as a
    /// spelling of a name (only as written).
    private static let neverNames = set("""
        feb apr jul aug sep sept oct nov dec monday tuesday wednesday thursday friday saturday sunday christmas easter
        """)

    /// Places that are also given names, or a spelling of one (Ася, Милан,
    /// Виктория): a name, except where they read as the place
    /// (`readsAsPlace`).
    private static let placeWords = set("""
        asia africa america europe china india israel london paris berlin rome georgia jordan milan florence sydney
        adelaide chelsea victoria virginia carolina florida
        """)

    /// Adjectives that are also given names (Роман): a name, except before a
    /// noun after "a" or "the".
    private static let adjectiveWords = set("roman romans asian")

    private static let determiners = set("a an the this that these those its their our his her my your every each")

    private static let placePrepositions = set("of in across over around throughout near into through above below beyond")

    /// Nouns that make the word before them the adjective or the place:
    /// "Roman numerals", "Milan Cathedral", "Victoria Station".
    private static let placeNouns = set("""
        numerals numeral empire emperor emperors mosaic mosaics column columns arch arches road roads bath baths coin coins
        soldier soldiers legion legions helmet helmets villa forum statue statues temple temples ruins type candle candles
        blinds nose aqueduct galley senate god gods army armies gladiator gladiators amphitheatre amphitheater city street
        station cathedral river harbour harbor bridge opera skyline airport square ink sponge falls lake bay coast
        """)

    /// Lower-case words that are also names, beyond `ordinaryWords`: in lower
    /// case they are the word ("aloe vera", "толстый роман").
    private static let lowerCaseWords = set("""
        gene art bob don drew eve norm herb vera destiny harmony liberty felicity patience prudence charity mercy serenity
        heaven honor honour sunny rice роман вера надежда любовь лев роза слава лада мир
        """)

    /// English words that are also names, or are spelled like one. In a
    /// sentence they count only with a capital a word would not have.
    private static let ordinaryWords = set("""
        abbey ace alder amber angel apple april archer arrow ash aspen august aurora autumn baker bank banks barber barn
        baron basil bass bay beach bear beck bell berg berry bill bird birch bishop black blade bloom blossom blue bond
        booth bow bowl box branch brand brave bright brook brooks brown buck bud bull burn burns bush butcher butler camp
        cannon carol carpenter carter case cash castle chance chase cherry chip christian church clay cliff cloud coal cole
        constant cook cooper coral corn cotton court cove crane cross crow crown crystal dale daisy dash dawn day dean deer
        den diamond dick dove drake dub duke dune eagle earl ember emerald english faith falcon farmer fern field fields
        finch fir fire fisher flint flora flower forest ford forge fox frank free french frost gale garden gardener gate
        gates gem ginger glass glen gold golden good grace grant grave graves gray green grey grove guy hall hammer harbor
        hardy harper hart haven hawk hay hazel heath heather hill hills holly home honey hook hope horn house hunt hunter
        ion iris iron isle ivory ivy jack jade jasmine jasper jay jean jet jewel joker joy judge june juniper key kid king
        kit kitty knight lake lamb lance land lane lark laurel leaf levy lily lion little lock long love lucky lynx major
        man maple marble march marina mark marsh martin mason master max may maya mayor melody merry mill miller mills mint
        mist moon moor moss mould myrtle nick nickel noble north nova oak ocean olive opal page painter palm pan park parker
        pat pearl penny pepper pike pine piper plum pole pond pool poppy porter potter power price prince prior queen ray
        read red reed reef rich ridge ring river rivers rob robin rock rocky rod rose rosemary rowan ruby rush rust sable
        sage sailor sand sands sandy savage scarlet seal set shark sharp shaw shell shepherd shore short silver singer skip
        sky slate small smith snow sol son song south sparrow spear spring star starling steel stein stern stone storm
        strong sue summer sun swan swift tanner temple ten terra thorn tiger timber tower town trinity turner vale van venus
        victor victory viola violet wade walker wall walls ward warren water waters weaver wells west wheat wheeler white
        will willow wilder winter winters wise wolf wood woods worth young
        """)
}
